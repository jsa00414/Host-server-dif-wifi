# iPhone SMS and call gateway

A jailbroken iPhone 6s (Dopamine, rootless, iOS 15.8.8) acts as the SIM-backed SMS and call gateway for the server.

```
Phone Gateway PWA (sms.vpstruelord.com)
  -> portal /api/sms/*  (portal login required)
  -> ssh + curl on the Proxmox host
  -> 127.0.0.1:8080 (iproxy over USB) -> sms_api.py on the phone (bearer token)
  -> clsms / clcall -> CLSMS tweak in SpringBoard -> CTMessageCenter / TUCallCenter
```

## Phone side (`/var/jb/var/mobile`)
- `sms_api.py`: localhost-only listener run by a launchd daemon (`com.proxmox.sms-api`). Needs `.sms_api_token` (48+ chars, mode 600). Calls are default-deny: only numbers in `.sms_api_call_allowlist` can be dialed.
- `build.sh`: compiles `clsms`, `clcall` and `CLSMS.dylib` on Linux. Install with `ldid -S`, put the binaries in `/var/jb/usr/bin` and the tweak plus plist in `/var/jb/usr/lib/TweakInject`, then respring. Requires the `ellekit` package.

## Proxmox host
- `iphone-ssh-tunnel.service`: `iproxy -s 127.0.0.1 2222:22`
- `iphone-sms-tunnel.service`: `iproxy -s 127.0.0.1 8080:8080`
- `/root/sms_api_token`, `/root/.ssh/iphone_ed25519`, `/root/iphone-credentials.txt` (all root-only)
- `iphone-charge-limit.timer` runs `iphone-charge-limit.sh idle` every 30 seconds. USB power stays off until a text, call, hangup, or activity read runs `iphone-charge-limit.sh on`. `iphone-charge-check.timer` runs `charge-check` every 5 hours. If the battery is under 30%, USB power stays on until that next check. `touch /var/lib/iphone-charge/force-on` keeps the port powered. The script does not cut power during DFU, recovery, or palera1n.
- `iphone-usb-tether.sh on` turns Personal Hotspot on over SSH (writes `State`/`UState` 1023 in `com.apple.MobileInternetSharing` and kickstarts `misd`), power-cycles the iPhone USB port, and takes a DHCP lease on the `ipheth` NIC. `iphone-tether-dhclient.sh` installs that address only. The phone root password is one line in `/root/.iphone-root-pass` (mode 600). dhclient's AppArmor profile is given execute permission for the hook in `/etc/apparmor.d/local/usr.sbin.dhclient`. Personal Hotspot has to be allowed on the phone, and the phone has to stay plugged in.
- `iphone-tether-watch.timer` runs `iphone-tether-watch.sh` every 15 seconds. It opens a short TCP connection to the VPS OpenVPN port, bound to `vmbr0`. After three misses it runs `iphone-usb-tether.sh on` and prefers the phone as the default route (the LAN gateway stays installed at metric 200). Two successes put the default route back on the LAN. A failed cycle waits 90 seconds before another power cycle.

The phone runs Dopamine 2.4.9 (iOS 15.8.8, TrollStore). Dopamine is semi-untethered: after a phone restart, open the Dopamine app and tap Jailbreak, then re-check the gateway. The SMS API daemon and tweak do not survive until that happens.

`iphone-rejailbreak.timer` ran palera1n and is no longer enabled. It does not apply to Dopamine. Keep it disabled.

## Portal login alert and LOCK reply
- With `PORTAL_LOGIN_SMS_TO` set in the portal env file, each successful sign-in texts that number through the phone gateway and asks the operator to reply LOCK.
- For `PORTAL_LOGIN_COMMAND_SECONDS` (default 300) after a sign-in, the portal polls the phone inbox every 10 seconds over the SSH tunnel, renewing USB power on each poll. A text that says LOCK, from the same number, received after the sign-in, starts a lock.
- A lock ends every session, blocks every sign-in path (cookie sessions, basic auth, password, code, passkey), and lasts `PORTAL_LOCKDOWN_MINUTES` (default 30). It survives a restart. The state is in `/opt/wireguard/portal-lockdown.json`; to unlock early, delete that file and restart `port-forward-ui.service`.
- HELP or ? from the same number replies with the command list. LOCK and HELP are only read during the window after a sign-in; the phone is not polled the rest of the time.
- Each lock texts a one-time 6-digit code ("reply: UNLOCK 123456"). Only `UNLOCK <code>` from the same number, sent after the lock, unlocks early. The code is stored as a salted hash in the lock file. Five wrong codes disable unlock by text until the lock ends, so a spoofed sender cannot guess it. Texts that say only UNLOCK get a reminder to include the code.
- While locked, the portal checks the phone every `PORTAL_UNLOCK_POLL_SECONDS` (default 120, minimum 15) for UNLOCK or HELP, switching USB power off between checks. A reply can take up to that long to be answered. After a restart it resumes and counts replies sent since the lock began. After an unlock, sign in again from scratch.
- Sender numbers can be spoofed, so UNLOCK works only with the code that was texted to the real phone.

## Telegram bot
- Runs inside the portal process (so `/lock` and `/unlock` share the real lock state). It starts only when `TELEGRAM_BOT_TOKEN` is set in the portal env file, and uses long polling, so no inbound port or webhook is needed.
- Only the owner is obeyed: `TELEGRAM_OWNER_ID` must match the sender and the private chat. Until it is set, the bot only replies to `/start` with the sender's Telegram ID. Group chats and other users are ignored. Commands older than 5 minutes are dropped, and the update offset is saved in `TELEGRAM_STATE_FILE`, so a restart cannot replay an old `/send`.
- Commands: `/status`, `/inbox [n]`, `/send <number> <message>`, `/lock` (replies with a one-time unlock code), `/unlock <code>` (same wrong-guess limit as the text unlock), `/help`.
- Incoming texts are forwarded to the owner chat (set `TELEGRAM_FORWARD_SMS=0` to turn this off). The first run records the newest text without sending history. The phone is polled every `TELEGRAM_SMS_POLL_SECONDS` (default 60) and USB power is held on while forwarding is on.
- Sign-in alerts and SMS-triggered lock events are mirrored to the owner chat. Telegram is not end-to-end encrypted for bots, so forwarded texts, including codes, pass through Telegram's servers.

## Squid proxy on the phone (`squid/`)
- Squid 7.8 is not packaged for iOS, so it was cross-compiled on a Linux machine with the iPhoneOS 15.6 SDK (`clang -target arm64-apple-ios15.0 -fuse-ld=lld -g0`). Configure flags: `--host=aarch64-apple-darwin --prefix=/var/jb/usr/local/squid --sysconfdir=/var/jb/etc/squid --disable-wccp --disable-wccpv2 --disable-snmp --disable-eui --disable-htcp --disable-epoll --disable-ident-lookups --without-openssl --disable-esi --disable-icap-client --disable-ecap --disable-cache-digests`. Build fixes needed: build `src/cf_gen` natively with `g++` first (it runs during the build), turn off debug info so clang does not call `dsymutil`, index the static libraries with `llvm-ranlib`, blank `export_dynamic_flag_spec` in the generated `libtool` scripts, add a stub archive that defines `lt__PROGRAM__LTX_preloaded_symbols` and `lt_libltdlc_LTX_preloaded_symbols`, and replace the `system()` call in `src/tools.cc` (unavailable on iOS; it only mailed an admin on fatal errors).
- Install layout on the phone: `/var/jb/usr/local/squid/{sbin/squid,libexec/unlinkd,share/...}`, config in `/var/jb/etc/squid/`, state in `/var/jb/var/squid/` (owned by `mobile`). Sign both binaries with `ldid -S`. `com.proxmox.squid.plist` runs it as `mobile` under launchd.
- Squid listens on the phone's `127.0.0.1:3128`. `iphone-squid-tunnel.service` forwards `192.168.8.162:3129` on Proxmox to it over USB (port 3128 on the host belongs to Proxmox's SPICE proxy) and adds an iptables rule dropping port 3129 from anything outside `192.168.8.0/24`. Use `http://192.168.8.162:3129` as the proxy address on the LAN. Caveat: the home router translates VPN traffic, so the server sees OpenVPN, WireGuard and VPS clients as `192.168.8.1`, which is inside that range. That means the VPS (checked: its public address shows as the home address when it uses the proxy) and any other VPN client can use the proxy too; the firewall cannot tell them apart. To restrict it further, add Squid proxy authentication.
- Squid only allows CONNECT to port 443, uses no disk cache, and strips the forwarded-for header. The phone has no `/etc/resolv.conf`, so `dns_nameservers` is set explicitly.
- Do not unpack a tarball made on another machine straight into `/var/jb`. Its top-level `./`, `usr` and `etc` entries carried the build user's ownership, which made PAM reject `/var/jb/usr` and stopped `sshd` and `login` from working. Build archives with `tar --owner=0 --group=0 --numeric-owner` from `usr` and `etc` (no `./` entry), and check `ls -ld /var/jb /var/jb/usr /var/jb/etc` afterwards (all `root:wheel`).
- Chain through the VPS: Squid on the phone uses `cache_peer 127.0.0.1 parent 3130` with `never_direct allow all`, so every request goes to a local-only tinyproxy on the VPS (`squid/vps/tinyproxy.conf`, `127.0.0.1:3130`) over an SSH tunnel held open by `com.proxmox.vps-tunnel.plist` on the phone. The exit address is the VPS public IP (checked: `74.208.76.213`). The tunnel uses its own key (`/var/jb/var/mobile/.ssh/vps_proxy_ed25519`) and a pinned VPS host key. On the VPS the `phoneproxy` user has a nologin shell and its `authorized_keys` line is `restrict,port-forwarding,permitopen="127.0.0.1:3130",command="/bin/false" <public key>`, so it can only forward to that one local port. If the tunnel is down, Squid fails the request instead of going direct (checked), so nothing leaks out through the home connection.

## Call audio experiments (`clmic/`)
- `CLMic.dylib` hooks `DSP_Routing_VP::PushMicInput` in `mediaserverd` (AudioToolbox offset `0x1a8da4`, iOS 15.8.8 19H422). During a call the uplink is 16 kHz mono float32 in four single-channel buffers. Buffer 2 carries the voice; the others sit near the noise floor.
- Logs go to `/private/var/tmp/clmic.log`: one `peaks` line per second with per-buffer levels, plus injection stats.
- Injection is off unless `/private/var/tmp/clmic.enable` exists. While it exists and a feed is open on `/private/var/tmp/clmic.in`, buffer 2 is replaced with 16 kHz signed 16-bit PCM from that FIFO and the other buffers are zeroed.
- `clmic-feed.py` (installed on the phone as `/var/jb/var/mobile/clmic-feed.py`) reads raw 16 kHz s16le on stdin and paces it into the FIFO at real-time speed. It waits for the call's mic stream before feeding.
- Rebuild with `clmic/build.sh` (same SDK and toolchain as `build.sh`).
- Conclusion (iOS 15.8.8, iPhone 6s): software mic injection is a dead end. Three stages were tried. The render buses (`DeferredRendererInput`, ABL in the fifth argument) never carry call voice either way. `PushMicInput` can be overwritten but the change never reaches the caller. `MicStream::IO_PerformInput` (buffer index 2) does reach the caller, but overwriting that live input buffer makes `mediaserverd` restart about every 12 seconds, so the audio is only static. The first builds also crashed `mediaserverd` (SIGSEGV in a render-path log helper, EXC_BAD_ACCESS). The current `CLMic.c` is the minimal mic-only injector with that crash removed; even so the ~12 s restart cycle remains, which is iOS restarting the audio server when its real-time input buffer is rewritten. Use the acoustic bridge (a speaker at the phone's mic, a mic at the phone's speaker) for caller audio instead.
- Final attempt (coherent array): writing the same PCM into all four mic-array buffers of `MicStream::IO_PerformInput` still restarts `mediaserverd` about every 13 seconds and produced no audible tone. This rules out AEC/beamformer divergence as the cause: overwriting `AURemoteIO`'s live real-time input buffer at all trips an audio watchdog restart. There is no `com.apple.audio.ActiveCall` bus in iOS 15.8.8; the uplink is `AURemoteIO` pulling mic input on its IO thread, which is the buffer that is protected. Software call-audio injection is closed on this device.
- Discovery (current build): the voice path only runs during a call. `DSP_Routing_VP::DeferredRendererInput` (offset `0x1abe34`) is the render stage. Its buffer list is the fifth argument and holds 256 float frames per call, and its fourth argument is the bus (0 or 1). Injection currently targets bus 0. Bus 0 is silent before injection, so it may be the speaker path, not the uplink. Confirm with a test call before relying on it.
- Not done yet: confirm which bus reaches the caller, capture the speaker output (`SpeakerStream::IO_PerformOutput`, offset `0x1a9514`), and add a streaming endpoint on the server.

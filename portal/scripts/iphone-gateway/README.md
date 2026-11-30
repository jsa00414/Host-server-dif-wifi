# iPhone SMS and call gateway

A jailbroken iPhone 6s (palera1n, rootless, iOS 15.8.8) acts as the SIM-backed SMS and call gateway for the server.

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

The jailbreak is semi-tethered and cannot be made to survive a reboot: palera1n uses the checkm8 bootrom bug, which the phone drops every time it starts. `iphone-rejailbreak.timer` keeps USB power on when the phone is up without the jailbreak, and runs `palera1n -l` by itself once the phone is in DFU. The button hold is still required: hold Power and Home, release Power, keep holding Home until the screen stays black.

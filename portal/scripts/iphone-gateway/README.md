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
- `iphone-charge-limit.timer` runs `iphone-charge-limit.sh` every 2 minutes. It turns off USB power (sysfs port `disable`) at 50% and turns it back on at 30%. While power is off, SMS and SSH are down except for a short probe that reads the battery. `touch /var/lib/iphone-charge/force-on` keeps the port powered. The script does nothing during DFU, recovery, or palera1n.

The jailbreak is semi-tethered: after a phone reboot, plug it in and run palera1n again. Create `force-on` before that so the charge limiter does not drop the cable mid-jailbreak.

# Proxmox host scripts

## 10-inch rack display

VM `105` (`rack-display`, `192.168.8.195`) is a small Debian kiosk for the 10-inch server display. It opens its own local rack site at `https://rack.internal/rack`, served by nginx on the VM (`setup-rack-site.sh`). Only the rack API calls go to the portal. The Router app opens the rack router admin page through `https://router.internal/`. That local proxy asks the router for gzip and keeps the admin page usable inside the rack console. If `/etc/rack-site/router.pass` is present, the proxy signs the display in so the Router app opens already logged in. The KVM view plays the appliance H.264 stream through `/api/rack/kvm/stream`. Proxmox and this display sit on the rack router LAN. That router uses Wi-Fi for internet, and the port Proxmox is plugged into is joined to the LAN bridge. `rack-lan-vpn-reply.sh` sends replies for VPN clients back out the LAN, because the host OpenVPN route would otherwise swallow them. If the rack router stops answering, `rack-wan-failover.timer` sends the VM through the Proxmox host. `attach-rack-display-usb.sh` passes the USB HDMI adapter and touchscreen through to VM 105. The HDMI capture dongle stays on `win11-hdmi`.

```bash
bash /root/create-rack-display-vm.sh
bash /usr/local/sbin/attach-rack-display-usb.sh
```

```bash
sudo bash /opt/wireguard/port-forward-ui/scripts/proxmox/ensure-rack-console.sh
```


## DNS (bypass Pi-hole)

Home LAN DNS normally goes:

`device → Flint → VPN → AdGuard → Pi-hole → Unbound`

That path can break Proxmox updates. These scripts send **only** the Proxmox host (`192.168.8.160`) to public DNS (`1.1.1.1`).

### Apply

From the VPS (with Flint reachable over OpenVPN):

```bash
# 1) Flint: DNAT Proxmox DNS away from Pi-hole
ROUTER_HOST=10.9.0.2 ROUTER_PASS='...' ./bypass-pihole-dns.sh

# 2) Allowlist Proxmox domains for other devices still on Pi-hole
./pihole-allow-proxmox.sh
```

After (1), renew DHCP on Proxmox if it uses DHCP. Static DNS to the router is rewritten by Flint DNAT either way.

## Plex LXC

`install-plex-lxc.sh` creates **CT 101** (`plex-server` @ `192.168.8.161`) with **Plex Media Server** on `:32400` (not Plex player/desktop).

Plex is **not** embedded in the portal. Use the Proxmox container (and optional public URL).

```bash
# On Proxmox host:
./install-plex-lxc.sh
# Optional: reverse-proxy prefs + NAS media mount (needs /root/.plex-nas.cred)
./configure-plex-server.sh

# Or from the VPS:
scp install-plex-lxc.sh configure-plex-server.sh root@192.168.8.160:/tmp/
ssh root@192.168.8.160 bash /tmp/install-plex-lxc.sh
ssh root@192.168.8.160 bash /tmp/configure-plex-server.sh
```

- **Claim/setup (use this):** **https://plex.vpstruelord.com/web**
- LAN IP `http://192.168.8.161:32400/web` only works on **home Wi‑Fi** or **home VPN** (not from the public internet)
- Media (if NAS mounted): `/mnt/media` inside the CT

`plex-vpn-relay.service` listens on the Proxmox OpenVPN address `10.9.0.20:32400` and forwards to the container. The public site in `/opt/truemail/Caddyfile` (container `truemail-caddy-1`) tries `192.168.8.161:32400` first and this address when that path fails, which covers `eno1` having no carrier.

`plex-egress.sh` (timer `plex-egress.timer`) sends the container's internet through that same VPN so Plex can reach plex.tv while the LAN port is down. The container's gateway is the host (`192.168.8.162`). Traffic from `192.168.8.161` is routed out `tun0` and rewritten to `10.9.0.20`, which the VPS already NATs to the internet.

`plex-ct-autostart.service` mounts the Elements USB and starts CT 101 at boot. If the NAS CIFS share at `/mnt/plex-nas` is down, it replaces the stuck autofs point with a real empty directory so the container still starts with USB libraries.
- WD Elements USB (host `/mnt/plex-usb` → CT `/mnt/usb`): detach from Windows VM 100, then:

```bash
# From repo (needs VPS_SSH_*):
python3 portal/scripts/proxmox/run-mount-plex-usb-via-vps.py
# Or on Proxmox:
./mount-plex-usb.sh && ./add-plex-usb-libraries.sh
```

Creates Plex libraries **USB Movies** / **USB TV** from folders like `Movies`, `New Movies`, `Kids Movies`, `TV Shows`, etc.

`DisableRemoteSecurity=1` is set until first claim so the public URL can finish setup.

## Chassis LEDs (Alienware AW-ELC)

`alienware-leds` on the Proxmox host drives:

- Alienware AW-ELC USB `187c:0550` (Aurora R14 ≈ **77** zones, ≤25 IDs/packet)
- `alienware-wmi` global brightness + `rgb_zones`

**Spectrum / on** plays a synced rainbow across all zones.
**Off** is ARGB-safe: static black at dim 0 (keeps the data line alive).

```bash
install -m 755 alienware-leds /usr/local/sbin/alienware-leds
install -m 755 aw-elc-usb-owner /usr/local/sbin/aw-elc-usb-owner
alienware-leds on|rainbow|off|auto|status
aw-elc-usb-owner status|to-windows|to-host
```

Motherboard lighting can only be owned by **one** side at a time (host script vs Windows VM FX Lighting). Portal **Settings → Chassis lighting** calls these binaries over SSH (`on` = spectrum).

AW-ELC uses USB slot **`usb5`** by default (Bluetooth occupies **`usb4`**).

## Hide HDMI Windows VM (VM 103 / `.188`)

`hide-vm103-from-software.sh` makes **win11-hdmi** look like bare metal to guest software (same idea as VM 102):

- `cpu: host,hidden=1,hv-vendor-id=GenuineIntel,flags=+pcid` (hide KVM CPUID / Hyper-V vendor leaf)
- Lenovo ThinkCentre M720q SMBIOS (matches the iGPU host)
- Disk serial/model/firmware spoofed as Samsung (`S4EVNX0N803188` / `SAMSUNG_MZVLB256HAHQ-000L7`) instead of `QEMU HARDDISK`
- CDROM removed (drops `QEMU QL-DT-ST-DVD`)
- NIC MAC `00:1B:21:12:B4:33` (Intel OUI, not Proxmox `BC:24:11`)
- QEMU guest agent off
- `kvm-apic.vapic=false`

Requires a VM restart. On Proxmox:

```bash
./hide-vm103-from-software.sh
# Config only (no reboot):
REBOOT=0 ./hide-vm103-from-software.sh
```

After the Proxmox change, run `hide-vm103-guest.ps1` **elevated** inside Windows once (disables Hyper-V/VBS so `HypervisorPresent` can clear), keep `192.168.8.188` via static IP or DHCP reservation for that MAC, then reboot.
## Windows RDP target (VM 102)

`create-rdp-target-vm.sh` builds **win11-rdp** (`Admin` / `RdpTarget2026!` by default) for Remote Desktop from VM 100.

If RDP says the password expired, keep the **same** password and run on Proxmox:

```bash
# On Proxmox host:
./fix-rdp-password-expiry.sh
# Optional overrides:
# RDP_ADMIN_USER=Admin RDP_ADMIN_PASS='RdpTarget2026!' VMID=102 ./fix-rdp-password-expiry.sh
```

That sets **Password never expires**, clears “must change password”, and re-applies the existing password via a one-shot AutoLogon script.

## Bluetooth (Windows VM)

`bt-usb-owner` hands the Realtek Bluetooth Radio USB `0bda:2852` (RTL8852 companion) between the Proxmox host and **Windows VM 100**, so controllers / headsets work in Windows when you use the PC over VPN / remote.

```bash
install -m 755 bt-usb-owner /usr/local/sbin/bt-usb-owner
bt-usb-owner status|to-windows|to-host
```

Portal **Settings → Bluetooth** calls this over SSH. Default slot is **`usb4`** (`host=0bda:2852,usb3=1`).

## Xbox controller (Windows VM)

`xbox-usb-owner` hands the Microsoft Xbox Series USB controller `045e:0b12` between the Proxmox host and **Windows VM 100**.

Do **not** map the same port twice (e.g. both `usb2: host=1-1` and `usb5: host=1-1`) — that makes the pad reconnect in a loop and fail in Windows.

```bash
install -m 755 xbox-usb-owner /usr/local/sbin/xbox-usb-owner
xbox-usb-owner status|to-windows|to-host
```

Portal **Settings → Xbox controller** calls this over SSH. Default slot is **`usb2`** (`host=045e:0b12,usb3=1`). Host `xpad` is blacklisted while Windows owns it.

## Elements USB → Plex

`elements-plex-hookup` mounts WD Elements (`1058:25a3`) at `/mnt/plex-usb` and binds it into **Plex CT 101** at `/mnt/usb`.

```bash
install -m 755 elements-plex-hookup /usr/local/sbin/elements-plex-hookup
install -m 755 mount-plex-usb.sh /usr/local/sbin/mount-plex-usb
elements-plex-hookup install          # udev + timer + auto-on
elements-plex-hookup status|attach|auto-on|auto-off
```

Portal **Settings → Elements USB (Plex)** shows status, **Attach to Plex**, and an **Auto-hookup** switch.

## Elements media pipeline (four libraries)

`elements-media-pipeline` turns the WD Elements drive into an upload → sort → Plex scan flow for these folders:

```
/mnt/plex-usb/inbox/movies/         → Movies/
/mnt/plex-usb/inbox/kids-movies/    → Kids Movies/
/mnt/plex-usb/inbox/tvshows/        → TV Shows/
/mnt/plex-usb/inbox/kids-tvshows/   → KIDS TV SHOWS/
```

```bash
install -m 755 elements-media-pipeline /usr/local/sbin/elements-media-pipeline
install -m 755 add-plex-usb-libraries.sh /usr/local/sbin/add-plex-usb-libraries
elements-media-pipeline ensure-dirs
elements-media-pipeline process   # inbox → four library folders
elements-media-pipeline scan      # create/refresh four Plex libs
elements-media-pipeline run       # process + scan
```

From the VPS:

```bash
python3 portal/scripts/proxmox/run-elements-pipeline-via-vps.py ensure-dirs
python3 portal/scripts/proxmox/run-elements-pipeline-via-vps.py run
```

Portal **Media** tab uploads into each folder; **Run pipeline** sorts and refreshes Plex.
TV episodes are sorted by `SxxExx` / `1x02` in the filename; movies stay flat under their library folder.

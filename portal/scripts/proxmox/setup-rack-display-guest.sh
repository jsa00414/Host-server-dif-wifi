#!/usr/bin/env bash
# Prepare the rack display VM to open the portal console.
# Run inside the VM as a sudo user, with ms912x-6.1.patch next to this script.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

# Router DNS does not answer this VM, and intercepted public DNS replies
# break systemd-resolved. The local forwarder sends plain UDP queries.
install -d /etc/systemd/system
cat >/etc/systemd/system/rack-dns-forward.service <<'UNIT'
[Unit]
Description=Forward rack display DNS with plain UDP
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/bin/python3 /usr/local/sbin/rack-dns-forward.py
Restart=always

[Install]
WantedBy=multi-user.target
UNIT

cat >/usr/local/sbin/rack-dns-forward.py <<'PY'
#!/usr/bin/env python3
import socket
import threading

LISTEN = ("127.0.0.1", 53)
UPSTREAM = ("1.1.1.1", 53)

def handle(sock, data, addr):
    upstream = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    upstream.settimeout(3)
    try:
        upstream.sendto(data, UPSTREAM)
        reply, _ = upstream.recvfrom(4096)
        sock.sendto(reply, addr)
    except OSError:
        pass
    finally:
        upstream.close()

def main():
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(LISTEN)
    while True:
        data, addr = sock.recvfrom(4096)
        threading.Thread(target=handle, args=(sock, data, addr), daemon=True).start()

if __name__ == "__main__":
    main()
PY
chmod 755 /usr/local/sbin/rack-dns-forward.py

cat >/etc/systemd/system/rack-resolv.service <<'UNIT'
[Unit]
Description=Point the rack display VM at the local DNS forwarder
After=rack-dns-forward.service
Requires=rack-dns-forward.service

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'rm -f /etc/resolv.conf; printf "nameserver 127.0.0.1\n" > /etc/resolv.conf'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT

# Flint answers portal.vpstruelord.com with the router address for this VM.
# The public portal is the one that serves the rack console.
# cloud-init rewrites /etc/hosts on boot, so keep that management off.
echo 'manage_etc_hosts: false' >/etc/cloud/cloud.cfg.d/99-rack-hosts.cfg
if ! grep -q 'portal.vpstruelord.com' /etc/hosts; then
  printf '\n74.208.76.213 portal.vpstruelord.com\n' >>/etc/hosts
fi

cat >/etc/systemd/system/rack-hosts.service <<'UNIT'
[Unit]
Description=Send the rack display VM to the public portal address
After=cloud-init.service

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'grep -q "portal.vpstruelord.com" /etc/hosts || printf "74.208.76.213 portal.vpstruelord.com\\n" >>/etc/hosts'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now rack-dns-forward.service rack-resolv.service rack-hosts.service

apt-get update
apt-get install -y --no-install-recommends \
  qemu-guest-agent \
  xserver-xorg xinit openbox lightdm \
  chromium \
  fonts-dejavu-core \
  dkms build-essential linux-headers-amd64 git \
  linux-image-amd64 \
  x11-xserver-utils x11-utils \
  usbutils

# The cloud kernel has no USB or DRM support, so boot the full kernel.
kernel="$(find /boot -maxdepth 1 -name 'vmlinuz-*-amd64' ! -name '*-cloud-*' -printf '%f\n' | sed 's/^vmlinuz-//' | sort -V | tail -1)"
[[ -n "$kernel" ]] || { echo "full amd64 kernel is missing" >&2; exit 1; }
cloud_kernels="$(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 'linux-image-*cloud*' 2>/dev/null | awk '$1 ~ /^ii/ {print $2}' || true)"
if [[ "$(uname -r)" == *-cloud-* ]]; then
  entry="$(grep -o "gnulinux-${kernel}-advanced-[^']*" /boot/grub/grub.cfg | head -1)"
  menu="$(grep -o "gnulinux-advanced-[^']*" /boot/grub/grub.cfg | head -1)"
  grub-reboot "${menu}>${entry}"
  echo "reboot, then run this script again to drop the cloud kernel"
elif [[ -n "$cloud_kernels" ]]; then
  # shellcheck disable=SC2086
  apt-get purge -y $cloud_kernels
  update-grub
fi

install -d -o rack -g rack /home/rack/.config/openbox
cat >/home/rack/.config/openbox/autostart <<'EOF'
#!/bin/sh
# Keep the panel awake and wait for the portal, then keep the rack console fullscreen.
xset s off -dpms s noblank
while ! curl -4 -fsS --max-time 5 -o /dev/null https://portal.vpstruelord.com/rack; do
  sleep 3
done
size="$(xrandr --current | awk '/^Screen 0/ {gsub(",", "", $11); print $8 "," $10}')"
chromium --kiosk --start-fullscreen --window-position=0,0 --window-size="${size:-1280,720}" \
  --noerrdialogs --disable-session-crashed-bubble \
  --check-for-update-interval=31536000 \
  https://portal.vpstruelord.com/rack &
EOF
chmod 755 /home/rack/.config/openbox/autostart
chown -R rack:rack /home/rack/.config

install -d /etc/lightdm/lightdm.conf.d
cat >/etc/lightdm/lightdm.conf.d/rack-autologin.conf <<'EOF'
[Seat:*]
autologin-user=rack
autologin-user-timeout=0
user-session=openbox
EOF

# MacroSilicon USB HDMI driver for Linux 6.1, pinned and patched to follow
# the vendor's MS913x enable and transfer sequence.
MS912X_COMMIT=73c03a923fa369e94d3c665cb474c107494a134b
patch_file="$(cd "$(dirname "$0")" && pwd)/ms912x-6.1.patch"
installed_patch=/usr/local/share/rack-display/ms912x-6.1.patch
[[ -f "$patch_file" ]] || { echo "missing $patch_file" >&2; exit 1; }
if ! cmp -s "$patch_file" "$installed_patch" ||
   ! dkms status -m ms912x -v 0.1 -k "$kernel" 2>/dev/null | grep -q installed; then
  dkms remove -m ms912x -v 0.1 --all >/dev/null 2>&1 || true
  rm -rf /opt/ms912x
  git init -q /opt/ms912x
  git -C /opt/ms912x fetch -q --depth 1 https://github.com/rhgndf/ms912x.git "$MS912X_COMMIT"
  git -C /opt/ms912x checkout -q FETCH_HEAD
  git -C /opt/ms912x apply "$patch_file"
  dkms add /opt/ms912x
  dkms install -m ms912x -v 0.1 -k "$kernel"
  install -D -m 644 "$patch_file" "$installed_patch"
fi
echo ms912x >/etc/modules-load.d/rack-display.conf

# Draw on the USB HDMI adapter when it is present.
install -d /etc/X11/xorg.conf.d
cat >/etc/X11/xorg.conf.d/10-rack-display.conf <<'EOF'
Section "OutputClass"
	Identifier "rack-usb-display"
	MatchDriver "ms912x"
	Driver "modesetting"
	Option "PrimaryGPU" "yes"
	Option "AccelMethod" "none"
EndSection

Section "ServerFlags"
	Option "BlankTime" "0"
	Option "StandbyTime" "0"
	Option "SuspendTime" "0"
	Option "OffTime" "0"
EndSection
EOF

# The adapter reports the HDMI panel a few seconds after boot.
cat >/usr/local/sbin/rack-display-wait.sh <<'EOF'
#!/bin/sh
for _ in $(seq 1 30); do
  found=0
  for card in /sys/class/drm/card[0-9]; do
    [ -e "$card/device/driver" ] || continue
    [ "$(basename "$(readlink "$card/device/driver")")" = ms912x ] || continue
    found=1
    for status in "$card"-*/status; do
      [ "$(cat "$status")" = connected ] && exit 0
    done
  done
  [ "$found" = 1 ] || exit 0
  sleep 1
done
exit 0
EOF
chmod 755 /usr/local/sbin/rack-display-wait.sh
install -d /etc/systemd/system/lightdm.service.d
cat >/etc/systemd/system/lightdm.service.d/rack-display.conf <<'EOF'
[Service]
ExecStartPre=/usr/local/sbin/rack-display-wait.sh
EOF

# Move the kiosk onto the adapter if it is plugged in after boot.
cat >/usr/local/sbin/rack-display-hotplug.sh <<'EOF'
#!/bin/sh
set -eu
log=/var/log/rack-display-hotplug.log
systemctl is-active -q lightdm || exit 0
/usr/local/sbin/rack-display-wait.sh
if ! grep -q 'OutputClass "rack-usb-display" setting' /var/log/Xorg.0.log 2>/dev/null; then
  echo "$(date -Is) restarting kiosk on USB HDMI adapter" >>"$log"
  systemctl restart lightdm
fi
EOF
chmod 755 /usr/local/sbin/rack-display-hotplug.sh

cat >/etc/systemd/system/rack-display-hotplug.service <<'UNIT'
[Unit]
Description=Move the rack kiosk onto a newly attached USB HDMI adapter

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/rack-display-hotplug.sh
UNIT

cat >/etc/udev/rules.d/99-rack-display.rules <<'EOF'
ACTION=="add", SUBSYSTEM=="drm", KERNEL=="card[0-9]", DRIVERS=="ms912x", RUN+="/bin/systemctl start --no-block rack-display-hotplug.service"
EOF

systemctl daemon-reload
systemctl disable rack-display-hotplug.service >/dev/null 2>&1 || true
systemctl enable qemu-guest-agent
systemctl set-default graphical.target
udevadm control --reload || true

echo "rack display guest prepared"

#!/usr/bin/env bash
# Prepare the rack display VM to open the portal console.
# Run inside the VM as a sudo user.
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
  usbutils

install -d -o rack -g rack /home/rack/.config/openbox
cat >/home/rack/.config/openbox/autostart <<'EOF'
#!/bin/sh
# Wait for the portal, then keep the rack console fullscreen.
while ! curl -4 -fsS --max-time 5 -o /dev/null https://portal.vpstruelord.com/rack; do
  sleep 3
done
chromium --kiosk --start-fullscreen --window-position=0,0 --window-size=1920,1080 \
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

# When a USB HDMI adapter appears, build the matching userspace/driver pieces.
cat >/usr/local/sbin/rack-display-hotplug.sh <<'EOF'
#!/bin/sh
set -eu
log=/var/log/rack-display-hotplug.log
lsusb >>"$log" || true
if lsusb | grep -Eq '17e9:|0711:'; then
  echo "DisplayLink adapter present; kernel udl/evdi handles the basic device" >>"$log"
fi
if lsusb | grep -Eq '534d:6021|534d:0821|345f:9132|345f:9133|345f:9135'; then
  if [ ! -d /opt/ms912x ]; then
    git clone --depth 1 https://github.com/rhgndf/ms912x.git /opt/ms912x >>"$log" 2>&1 || exit 0
  fi
  dkms install /opt/ms912x >>"$log" 2>&1 || true
fi
EOF
chmod 755 /usr/local/sbin/rack-display-hotplug.sh

cat >/etc/systemd/system/rack-display-hotplug.service <<'UNIT'
[Unit]
Description=Prepare drivers for a USB HDMI rack display
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/rack-display-hotplug.sh

[Install]
WantedBy=multi-user.target
UNIT

cat >/etc/udev/rules.d/99-rack-display.rules <<'EOF'
ACTION=="add", SUBSYSTEM=="usb", RUN+="/bin/systemctl start --no-block rack-display-hotplug.service"
EOF

systemctl enable qemu-guest-agent rack-display-hotplug.service
systemctl set-default graphical.target
udevadm control --reload || true

echo "rack display guest prepared"

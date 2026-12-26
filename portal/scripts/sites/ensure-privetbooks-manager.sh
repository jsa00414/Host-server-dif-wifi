#!/usr/bin/env bash
# Give a key SFTP access to the Privet Books site and the Truemailor public pages.
#   sudo bash ensure-privetbooks-manager.sh
#   sudo bash ensure-privetbooks-manager.sh --add-key 'ssh-ed25519 AAAA... comment'
set -euo pipefail

USER_NAME="privetbooks"
PRIVET_SITE="/opt/truemail/www/privetbooks"
TRUEMAILOR_SITE="/opt/truemail/www/site"
TRUEMAILOR_LEGAL="/opt/truemail/www/legal"
CHROOT="/var/lib/privetbooks"
HOME_DIR="/home/privetbooks"
AUTH_KEYS="${HOME_DIR}/.ssh/authorized_keys"
SSHD_CONFIG="/etc/ssh/sshd_config"
MOUNT_UNIT="/etc/systemd/system/privetbooks-site-bind.service"
BEGIN="# BEGIN PRIVETBOOKS-MANAGER"
END="# END PRIVETBOOKS-MANAGER"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "run as root" >&2
  exit 1
fi

add_key=""
if [[ "${1:-}" == "--add-key" ]]; then
  add_key="${2:-}"
  [[ -n "$add_key" ]] || { echo "missing public key" >&2; exit 1; }
fi

for dir in "$PRIVET_SITE" "$TRUEMAILOR_SITE" "$TRUEMAILOR_LEGAL"; do
  [[ -d "$dir" ]] || { echo "missing $dir" >&2; exit 1; }
done

if ! id "$USER_NAME" >/dev/null 2>&1; then
  useradd --system --home-dir "$HOME_DIR" --shell /usr/sbin/nologin --no-create-home "$USER_NAME"
fi
usermod --home "$HOME_DIR" --shell /usr/sbin/nologin "$USER_NAME"
passwd -l "$USER_NAME" >/dev/null

install -d -m 755 -o root -g root "$HOME_DIR" "$HOME_DIR/.ssh" "$CHROOT"
install -d -m 755 -o root -g root "$CHROOT/site" "$CHROOT/truemailor" "$CHROOT/truemailor-legal"
touch "$AUTH_KEYS"
chown root:root "$AUTH_KEYS"
chmod 644 "$AUTH_KEYS"

own_site() {
  local dir="$1"
  chown -R "$USER_NAME:$USER_NAME" "$dir"
  chmod -R a+rX "$dir"
  find "$dir" -type d -exec chmod 755 {} +
}
own_site "$PRIVET_SITE"
own_site "$TRUEMAILOR_SITE"
own_site "$TRUEMAILOR_LEGAL"

cat > "$MOUNT_UNIT" <<EOF
[Unit]
Description=Bind Privet Books and Truemailor pages into the manager chroot
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'findmnt -n ${CHROOT}/site >/dev/null || mount --bind ${PRIVET_SITE} ${CHROOT}/site'
ExecStart=/bin/sh -c 'findmnt -n ${CHROOT}/truemailor >/dev/null || mount --bind ${TRUEMAILOR_SITE} ${CHROOT}/truemailor'
ExecStart=/bin/sh -c 'findmnt -n ${CHROOT}/truemailor-legal >/dev/null || mount --bind ${TRUEMAILOR_LEGAL} ${CHROOT}/truemailor-legal'
ExecStop=/bin/sh -c 'findmnt -n ${CHROOT}/truemailor-legal >/dev/null && umount ${CHROOT}/truemailor-legal || true'
ExecStop=/bin/sh -c 'findmnt -n ${CHROOT}/truemailor >/dev/null && umount ${CHROOT}/truemailor || true'
ExecStop=/bin/sh -c 'findmnt -n ${CHROOT}/site >/dev/null && umount ${CHROOT}/site || true'

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable privetbooks-site-bind.service
systemctl restart privetbooks-site-bind.service
findmnt -n "$CHROOT/site" >/dev/null
findmnt -n "$CHROOT/truemailor" >/dev/null
findmnt -n "$CHROOT/truemailor-legal" >/dev/null

python3 - "$SSHD_CONFIG" "$BEGIN" "$END" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
begin, end = sys.argv[2], sys.argv[3]
block = """# BEGIN PRIVETBOOKS-MANAGER
Match User privetbooks
    ChrootDirectory /var/lib/privetbooks
    ForceCommand internal-sftp -u 0022 -d /
    AllowTcpForwarding no
    X11Forwarding no
    AllowAgentForwarding no
    PermitTunnel no
    PermitTTY no
    MaxAuthTries 12
    LogLevel VERBOSE
# END PRIVETBOOKS-MANAGER
"""
text = path.read_text(encoding="utf-8")
if begin in text and end in text:
    pre = text.split(begin, 1)[0]
    post = text.split(end, 1)[1]
    text = pre.rstrip() + "\n\n" + block + post.lstrip("\n")
else:
    text = text.rstrip() + "\n\n" + block
path.write_text(text, encoding="utf-8")
PY

sshd -t
systemctl reload ssh

if [[ -n "$add_key" ]]; then
  python3 - "$AUTH_KEYS" "$add_key" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
raw = sys.argv[2].strip()
parts = raw.split()
if len(parts) < 2 or not parts[0].startswith(("ssh-", "ecdsa-", "sk-")):
    raise SystemExit("not an SSH public key")
blob = parts[1]
kept = []
if path.is_file():
    for line in path.read_text(encoding="utf-8").splitlines():
        if blob in line.split():
            continue
        if line.strip():
            kept.append(line)
kept.append(f'restrict {raw}')
path.write_text("\n".join(kept) + "\n", encoding="utf-8")
PY
  chown root:root "$AUTH_KEYS"
  chmod 644 "$AUTH_KEYS"
fi

echo "site manager ready"
echo "sftp ${USER_NAME}@ this host"
echo "  /site              Privet Books"
echo "  /truemailor        truemailor.com"
echo "  /truemailor-legal  privacy and terms pages"

#!/usr/bin/env bash
# Give a key SFTP access to the Privet Books site only.
#   sudo bash ensure-privetbooks-manager.sh
#   sudo bash ensure-privetbooks-manager.sh --add-key 'ssh-ed25519 AAAA... comment'
set -euo pipefail

USER_NAME="privetbooks"
SITE="/opt/truemail/www/privetbooks"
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

[[ -d "$SITE" ]] || { echo "missing $SITE" >&2; exit 1; }

if ! id "$USER_NAME" >/dev/null 2>&1; then
  useradd --system --home-dir "$HOME_DIR" --shell /usr/sbin/nologin --no-create-home "$USER_NAME"
fi
usermod --home "$HOME_DIR" --shell /usr/sbin/nologin "$USER_NAME"
passwd -l "$USER_NAME" >/dev/null

install -d -m 755 -o root -g root "$HOME_DIR" "$HOME_DIR/.ssh" "$CHROOT"
install -d -m 755 -o root -g root "$CHROOT/site"
touch "$AUTH_KEYS"
chown root:root "$AUTH_KEYS"
chmod 644 "$AUTH_KEYS"

chown -R "$USER_NAME:$USER_NAME" "$SITE"
chmod -R a+rX "$SITE"
find "$SITE" -type d -exec chmod 755 {} +

cat > "$MOUNT_UNIT" <<EOF
[Unit]
Description=Bind the Privet Books site into the manager chroot
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'findmnt -n ${CHROOT}/site >/dev/null || mount --bind ${SITE} ${CHROOT}/site'
ExecStop=/bin/sh -c 'findmnt -n ${CHROOT}/site >/dev/null && umount ${CHROOT}/site || true'

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now privetbooks-site-bind.service
if ! findmnt -n "$CHROOT/site" >/dev/null; then
  mount --bind "$SITE" "$CHROOT/site"
fi

python3 - "$SSHD_CONFIG" "$BEGIN" "$END" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
begin, end = sys.argv[2], sys.argv[3]
block = """# BEGIN PRIVETBOOKS-MANAGER
Match User privetbooks
    ChrootDirectory /var/lib/privetbooks
    ForceCommand internal-sftp -u 0022 -d /site
    AllowTcpForwarding no
    X11Forwarding no
    AllowAgentForwarding no
    PermitTunnel no
    PermitTTY no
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
# Drop any existing line for this key blob, then add the restricted line.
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

echo "privetbooks manager ready"
echo "sftp ${USER_NAME}@ this host, then edit files in /site"

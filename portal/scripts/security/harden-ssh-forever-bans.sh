#!/usr/bin/env bash
# SSH progressive bans via fail2ban:
#   sshd:     3 fails → 10 minute ban (same day window)
#   recidive: 5 ban rounds in 1 day → permanent ban
# Also re-applies a manual forever-ban list (permanent).
# Safe to re-run.
set -euo pipefail

JAIL_DROPIN="${JAIL_DROPIN:-/etc/fail2ban/jail.d/sshd-forever.conf}"
BAN_LIST_SRC="${BAN_LIST_SRC:-}"
BAN_LIST_DST="${BAN_LIST_DST:-/opt/servermanager/panel/ssh-forever-bans.txt}"
IGNORE_LIST="${IGNORE_LIST:-/opt/servermanager/panel/fail2ban-ignoreips.txt}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SSHD_BANTIME="${SSHD_BANTIME:-10m}"
SSHD_FINDTIME="${SSHD_FINDTIME:-1d}"
SSHD_MAXRETRY="${SSHD_MAXRETRY:-3}"
RECIDIVE_MAXRETRY="${RECIDIVE_MAXRETRY:-5}"
RECIDIVE_FINDTIME="${RECIDIVE_FINDTIME:-1d}"

if [[ -z "$BAN_LIST_SRC" ]]; then
  if [[ -f "$SCRIPT_DIR/ssh-forever-ban-list.txt" ]]; then
    BAN_LIST_SRC="$SCRIPT_DIR/ssh-forever-ban-list.txt"
  elif [[ -f "$BAN_LIST_DST" ]]; then
    BAN_LIST_SRC="$BAN_LIST_DST"
  else
    BAN_LIST_SRC=""
  fi
fi

if ! command -v fail2ban-client >/dev/null 2>&1; then
  echo "fail2ban-client not found" >&2
  exit 1
fi

mkdir -p "$(dirname "$JAIL_DROPIN")" /opt/servermanager/panel

if [[ ! -f /etc/fail2ban/filter.d/recidive.conf ]]; then
  echo "missing /etc/fail2ban/filter.d/recidive.conf" >&2
  exit 1
fi

# Silence 'allowipv6 not defined in Definition' (lives in fail2ban.conf, not jail).
cat >/etc/fail2ban/fail2ban.local <<'CONF'
[DEFAULT]
allowipv6 = auto
CONF
echo "wrote /etc/fail2ban/fail2ban.local"

# Never jail localhost / RFC1918 / operator allowlist (Cloud Agent egress, etc.).
mkdir -p "$(dirname "$IGNORE_LIST")"
IGNORE_SEED="${IGNORE_SEED:-}"
if [[ -z "$IGNORE_SEED" && -f "$SCRIPT_DIR/fail2ban-ignoreips.txt" ]]; then
  IGNORE_SEED="$SCRIPT_DIR/fail2ban-ignoreips.txt"
fi
if [[ ! -f "$IGNORE_LIST" ]]; then
  if [[ -n "$IGNORE_SEED" && -f "$IGNORE_SEED" ]]; then
    cp "$IGNORE_SEED" "$IGNORE_LIST"
  else
    cat >"$IGNORE_LIST" <<'EOF'
# fail2ban ignoreip — one IP or CIDR per line. Managed with harden-ssh-forever-bans.sh
127.0.0.1/8
10.0.0.0/8
172.16.0.0/12
192.168.0.0/16
EOF
  fi
  chmod 600 "$IGNORE_LIST"
  echo "created $IGNORE_LIST"
elif [[ -n "$IGNORE_SEED" && -f "$IGNORE_SEED" ]]; then
  # Merge seed entries into the live ignore list without dropping operator edits.
  {
    cat "$IGNORE_LIST"
    echo
    cat "$IGNORE_SEED"
  } | awk 'BEGIN{hdr=0} /^#/ || NF==0 { if(!hdr++){ print "# fail2ban ignoreip — one IP or CIDR per line"; } next } NF && !seen[$0]++{ips[++n]=$0} END{print "# fail2ban ignoreip — one IP or CIDR per line"; for(i=1;i<=n;i++) print ips[i]}' >"${IGNORE_LIST}.tmp"
  mv "${IGNORE_LIST}.tmp" "$IGNORE_LIST"
  chmod 600 "$IGNORE_LIST"
fi
IGNORE_IPS=()
while read -r line; do
  [[ -z "$line" || "$line" =~ ^# ]] && continue
  IGNORE_IPS+=("$line")
done <"$IGNORE_LIST"
# Always keep loopback even if the file was emptied.
IGNORE_IPS+=(127.0.0.1/8)
# Unique preserve order
IGNORE_JOIN=$(printf '%s\n' "${IGNORE_IPS[@]}" | awk 'NF && !seen[$0]++' | tr '\n' ' ' | sed 's/[[:space:]]*$//')
echo "ignoreip: $IGNORE_JOIN"

# systemd journal backend abort()s on this VPS (libsystemd sd-journal assert).
# Force auth.log polling for sshd and file polling for recidive.
BACKEND_DROPIN="/etc/fail2ban/jail.d/00-backend-file.conf"
cat >"$BACKEND_DROPIN" <<CONF
# Avoid systemd journal backend — it abort()s on this host's libsystemd.
[DEFAULT]
backend = polling
ignoreip = ${IGNORE_JOIN}

[sshd]
enabled = true
backend = polling
logpath = /var/log/auth.log
ignoreip = ${IGNORE_JOIN}
CONF
echo "wrote $BACKEND_DROPIN"

# Debian ships backend=systemd here; keep nftables but force polling.
if [[ -f /etc/fail2ban/jail.d/defaults-debian.conf ]]; then
  cat >/etc/fail2ban/jail.d/defaults-debian.conf <<CONF
[DEFAULT]
banaction = nftables
banaction_allports = nftables[type=allports]
backend = polling
ignoreip = ${IGNORE_JOIN}

[sshd]
enabled = true
CONF
  echo "rewrote /etc/fail2ban/jail.d/defaults-debian.conf (polling)"
fi

cat >"$JAIL_DROPIN" <<CONF
# Managed by harden-ssh-forever-bans.sh
# Policy: 3 fails → ${SSHD_BANTIME}; 5 rounds in ${RECIDIVE_FINDTIME} → permanent
[sshd]
enabled = true
bantime = ${SSHD_BANTIME}
findtime = ${SSHD_FINDTIME}
maxretry = ${SSHD_MAXRETRY}
backend = polling
logpath = /var/log/auth.log
ignoreip = ${IGNORE_JOIN}

[recidive]
enabled = true
filter = recidive
logpath = /var/log/fail2ban.log
backend = polling
banaction = %(banaction_allports)s
bantime = -1
findtime = ${RECIDIVE_FINDTIME}
maxretry = ${RECIDIVE_MAXRETRY}
ignoreip = ${IGNORE_JOIN}
CONF
echo "wrote $JAIL_DROPIN"
echo "  sshd:     maxretry=${SSHD_MAXRETRY} bantime=${SSHD_BANTIME} findtime=${SSHD_FINDTIME}"
echo "  recidive: maxretry=${RECIDIVE_MAXRETRY} bantime=-1 findtime=${RECIDIVE_FINDTIME}"

if [[ -n "$BAN_LIST_SRC" && -f "$BAN_LIST_SRC" ]]; then
  {
    echo "# Permanent sshd/recidive bans — managed by harden-ssh-forever-bans.sh"
    echo "# Updated: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    if [[ -f "$BAN_LIST_DST" ]]; then
      grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' "$BAN_LIST_DST" || true
    fi
    grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' "$BAN_LIST_SRC" || true
  } | awk '
    BEGIN { hdr=0 }
    /^#/ { next }
    NF {
      if (!seen[$0]++) ips[++n]=$0
    }
    END {
      print "# Permanent ssh / recidive bans — managed by harden-ssh-forever-bans.sh"
      print "# Updated: '"$(date -u +%Y-%m-%dT%H:%M:%SZ)"'"
      print "# Policy note: auto path is 3 fails→10m; 5 rounds/day→permanent"
      for (i=1;i<=n;i++) print ips[i]
    }
  ' >"${BAN_LIST_DST}.tmp"
  mv "${BAN_LIST_DST}.tmp" "$BAN_LIST_DST"
  chmod 600 "$BAN_LIST_DST"
  echo "ban list: $BAN_LIST_DST ($(grep -cE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' "$BAN_LIST_DST") IPs)"
fi

systemctl reload fail2ban 2>/dev/null || systemctl restart fail2ban
# reload sometimes does not pick new jails — restart if recidive missing
sleep 1
if ! fail2ban-client status recidive >/dev/null 2>&1; then
  systemctl restart fail2ban
  sleep 2
fi

echo "sshd bantime:     $(fail2ban-client get sshd bantime 2>/dev/null || echo '?')"
echo "sshd maxretry:    $(fail2ban-client get sshd maxretry 2>/dev/null || echo '?')"
echo "recidive bantime: $(fail2ban-client get recidive bantime 2>/dev/null || echo '?')"
echo "recidive maxretry:$(fail2ban-client get recidive maxretry 2>/dev/null || echo '?')"

# Manual forever list → recidive jail (permanent); never ban ignoreips.
is_ignored() {
  local ip="$1" entry
  for entry in "${IGNORE_IPS[@]}"; do
    [[ "$entry" == "$ip" ]] && return 0
    # crude CIDR match for /8 /12 /16 private ranges used above
    if [[ "$entry" == */* ]]; then
      python3 - "$ip" "$entry" <<'PY' 2>/dev/null && return 0
import ipaddress, sys
try:
  raise SystemExit(0 if ipaddress.ip_address(sys.argv[1]) in ipaddress.ip_network(sys.argv[2], strict=False) else 1)
except Exception:
  raise SystemExit(1)
PY
    fi
  done
  return 1
}

if [[ -f "$BAN_LIST_DST" ]] && fail2ban-client status recidive >/dev/null 2>&1; then
  ok=0
  skip=0
  ignored=0
  while read -r ip; do
    [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
    if is_ignored "$ip"; then
      ignored=$((ignored + 1))
      fail2ban-client set recidive unbanip "$ip" >/dev/null 2>&1 || true
      fail2ban-client set sshd unbanip "$ip" >/dev/null 2>&1 || true
      continue
    fi
    if fail2ban-client get recidive banip 2>/dev/null | tr ' ' '\n' | grep -qx "$ip"; then
      skip=$((skip + 1))
      continue
    fi
    if fail2ban-client set recidive banip "$ip" >/dev/null; then
      ok=$((ok + 1))
    fi
  done < <(grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' "$BAN_LIST_DST")
  echo "recidive forever list: banned_new=$ok already=$skip ignored=$ignored"
fi

# Ensure ignoreips are not currently banned (self-lockout recovery).
if fail2ban-client status recidive >/dev/null 2>&1; then
  for ip in "${IGNORE_IPS[@]}"; do
    [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
    fail2ban-client set recidive unbanip "$ip" >/dev/null 2>&1 || true
    fail2ban-client set sshd unbanip "$ip" >/dev/null 2>&1 || true
  done
fi

echo
echo "=== sshd ==="
fail2ban-client status sshd | grep -E 'Currently banned|Total banned|maxretry|Banned IP' || fail2ban-client status sshd | tail -8
echo "=== recidive (permanent) ==="
fail2ban-client status recidive | grep -E 'Currently banned|Total banned|Banned IP' || fail2ban-client status recidive | tail -8

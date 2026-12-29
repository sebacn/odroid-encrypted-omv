#!/bin/bash
# Make OpenMediaVault wait for the encrypted data disks. Run as root.
#   data-disks.sh install         set up or update the waiting
#   hc4-data-disks remove         undo it
#   hc4-data-disks status         show the disks
#   hc4-data-disks retry          check again and start the services
#   hc4-data-disks start-anyway   start the services with a disk missing, until reboot
# It never formats, opens or changes a disk. OpenMediaVault's LUKS plugin does that.
# Works from a folder or straight from GitHub:
#   curl -fsSL <address of this file> | bash -s -- install
set -euo pipefail

RAW="${RAW:-https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/${REF:-main}/remote-unlock/hc4}"

CRYPTTAB="${CRYPTTAB:-/etc/crypttab}"
FSTAB="${FSTAB:-/etc/fstab}"
MAPPER="${MAPPER:-/dev/mapper}"
SKIP="${SKIP:-/run/hc4-data-disks.skip}"
TIMEOUT="${TIMEOUT:-120}"
SELF=/usr/local/sbin/hc4-data-disks
UNITS=/etc/systemd/system
# These use the data, so they do not start without it
NEED=(smbd nmbd nfs-server rsync docker)
# The web interface only waits, so you can still use it to repair a disk
WAIT=(openmediavault-engined)

# Encrypted disks, without the root disk
names() {
  [[ -e $CRYPTTAB ]] || return 0
  awk '!/^[ \t]*#/ && NF >= 2 && $4 !~ /(^|,)(initramfs|noauto)(,|$)/ {print $1}' "$CRYPTTAB"
}

# OpenMediaVault mounts its file systems below /srv
mounts() { awk '!/^[ \t]*#/ && $2 ~ /^\/srv\// && $4 !~ /(^|,)noauto(,|$)/ {print $1, $2}' "$FSTAB"; }

# Print what is not ready yet
missing() {
  local name spec dir dev closed=
  while read -r name; do
    [[ -e $MAPPER/$name ]] || { echo "locked: $name"; closed=1; }
  done < <(names)
  [[ -z $closed ]] || return 0
  while read -r spec dir; do
    dir=$(printf '%b' "$dir")               # fstab writes a space as \040
    dev=$(findfs "$spec" 2>/dev/null) || continue
    # Only file systems on encrypted disks count, not a USB stick
    [[ $dev == "$MAPPER"/* || $dev == /dev/dm-* ]] || continue
    mountpoint -q "$dir" || echo "not mounted: $dir"
  done < <(mounts)
}

report() { systemctl start --no-block "hc4-data-disks-report@$1.service" || true; }

wait_ready() {
  [[ -n $(names) ]] || { echo "No encrypted data disks."; return 0; }
  if [[ -e $SKIP ]]; then echo "Not waiting: start-anyway was used."; return 0; fi
  local end=$((SECONDS + TIMEOUT)) left
  udevadm settle --timeout=10 || true
  while left=$(missing); [[ -n $left ]]; do
    if ((SECONDS >= end)); then
      echo "Data disks not ready after $TIMEOUT s:" >&2
      echo "$left" >&2
      report failed
      return 1
    fi
    sleep 1
  done
  echo "Data disks are ready."
  report ok
}

start_services() {
  systemctl restart hc4-data-disks.service
  local unit
  for unit in "${NEED[@]}"; do
    if systemctl is-enabled -q "$unit" 2>/dev/null; then systemctl start "$unit"; fi
  done
}

# Copy this script to $SELF, also when it was piped into bash
install_self() {
  local file="${BASH_SOURCE[0]:-}" tmp
  tmp=$(mktemp)
  if [[ -f $file ]]; then
    cat "$file" > "$tmp"
  else
    curl -fsSL "$RAW/data-disks.sh" -o "$tmp"
  fi
  bash -n "$tmp"
  install -m 755 "$tmp" "$SELF"
  rm -f "$tmp"
}

install_units() {
  local unit
  install_self
  cat > "$UNITS/hc4-data-disks.service" <<UNIT
[Unit]
Description=Wait for the encrypted data disks
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$SELF wait
TimeoutStartSec=$((TIMEOUT + 60))

[Install]
WantedBy=multi-user.target
UNIT
  cat > "$UNITS/hc4-data-disks-report@.service" <<UNIT
[Unit]
Description=Report the state of the data disks to the phone
Wants=network-online.target
After=network-online.target
ConditionPathExists=/etc/hc4-unlock/config

[Service]
Type=oneshot
Environment=CA=/etc/ssl/certs/ca-certificates.crt
ExecStart=/usr/local/lib/hc4-unlock/client.sh event data-%i
UNIT
  for unit in "${NEED[@]}" "${WAIT[@]}"; do
    mkdir -p "$UNITS/$unit.service.d"
    printf '[Unit]\n%s=hc4-data-disks.service\nAfter=hc4-data-disks.service\n' \
      "$([[ " ${WAIT[*]} " == *" $unit "* ]] && echo Wants || echo Requires)" \
      > "$UNITS/$unit.service.d/hc4-data-disks.conf"
  done
  systemctl daemon-reload
  systemctl enable hc4-data-disks.service
}

remove_units() {
  local unit
  systemctl disable hc4-data-disks.service || true
  for unit in "${NEED[@]}" "${WAIT[@]}"; do
    rm -f "$UNITS/$unit.service.d/hc4-data-disks.conf"
    rmdir --ignore-fail-on-non-empty "$UNITS/$unit.service.d" 2>/dev/null || true
  done
  rm -f "$UNITS/hc4-data-disks.service" "$UNITS/hc4-data-disks-report@.service" "$SELF"
  systemctl daemon-reload
}

cmd="${1:-}"
case "$cmd" in wait|status) ;; *) [[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; } ;; esac
case "$cmd" in
  install) install_units; echo "Installed. It takes effect at the next start." ;;
  remove) remove_units; echo "Removed. The disks were not changed." ;;
  wait) wait_ready ;;
  status)
    [[ -n $(names) ]] || { echo "No encrypted data disks in $CRYPTTAB."; exit 0; }
    left=$(missing); echo "${left:-All data disks are unlocked and mounted.}" ;;
  retry) rm -f "$SKIP"; start_services ;;
  start-anyway) : > "$SKIP"; start_services ;;
  *) echo "Use: install, remove, status, retry or start-anyway" >&2; exit 1 ;;
esac

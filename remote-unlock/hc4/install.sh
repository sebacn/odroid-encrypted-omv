#!/bin/bash
# Add or remove phone approval on a running HC4. Run as root.
#   ./install.sh https://your.domain     add
#   ./install.sh remove                  remove, including its disk key
# Your own passphrase and SSH unlock are not changed.
set -euo pipefail
SLOT=7                       # LUKS key slot used only for this
CONF=/etc/hc4-unlock
LIB=/usr/local/lib/hc4-unlock
IT=/etc/initramfs-tools
MAPPER="${MAPPER:-armbian-root}"
NAME="${NAME:-hc4}"

[[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
cd "$(dirname "$0")"
arg="${1:?Give the server address, for example https://your.domain, or: remove}"

dev=$(cryptsetup status "$MAPPER" | awk '$1 == "device:" {print $2}')
[[ -b $dev ]] || { echo "Encrypted root $MAPPER not found." >&2; exit 1; }
slot_used() { cryptsetup luksDump "$dev" | grep -qE "^  $SLOT: luks2"; }

if [[ $arg == remove ]]; then
  if slot_used; then
    echo "Enter your own disk passphrase to remove the approval key."
    cryptsetup luksKillSlot "$dev" "$SLOT"
  fi
  rm -rf "$CONF" "$LIB" "$IT/hooks/hc4-unlock" \
    "$IT/scripts/init-premount/hc4-unlock" "$IT/scripts/init-bottom/hc4-unlock" \
    "$IT/scripts/local-bottom/hc4-unlock"
  update-initramfs -u
  echo "Removed. On the server run: docker compose run --rm hc4-unlock remove-device $NAME"
  exit
fi

[[ $arg =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?/?$ ]] || { echo "Use https://your.domain" >&2; exit 1; }
[[ $NAME =~ ^[a-z0-9-]{1,32}$ ]] || { echo "NAME: use a-z, 0-9 and -" >&2; exit 1; }
[[ ! -e $CONF/config ]] || { echo "Already installed. Run '$0 remove' first." >&2; exit 1; }
if slot_used; then echo "LUKS key slot $SLOT is already in use." >&2; exit 1; fi
[[ -e /usr/share/initramfs-tools/hooks/dropbear ]] || { echo "dropbear-initramfs is missing." >&2; exit 1; }
url="${arg%/}/hc4-unlock"

if ! command -v curl >/dev/null || [[ ! -e /etc/ssl/certs/ca-certificates.crt ]]; then
  apt-get update; apt-get install -y curl ca-certificates
fi
[[ $(curl -fsS --max-time 20 "$url/time") =~ ^[0-9]+$ ]] || {
  echo "$url does not answer. Set up the server first." >&2; exit 1; }

umask 077
random() { od -An -tx1 -N32 /dev/urandom | tr -d ' \n'; }
token=$(random); here=$(random); there=$(random)

echo "Enter your own disk passphrase to add the approval key."
# The key is random, so a slow key derivation would only delay the boot
cryptsetup luksAddKey --key-slot "$SLOT" --pbkdf pbkdf2 --pbkdf-force-iterations 1000 \
  "$dev" <(printf '%s%s' "$here" "$there")

mkdir -p "$CONF"
printf 'URL=%s\nTOKEN=%s\nKEY_PART=%s\n' "$url" "$token" "$here" > "$CONF/config"
install -D -m 755 client.sh "$LIB/client.sh"
install -D -m 755 initramfs-hook "$IT/hooks/hc4-unlock"
install -D -m 755 initramfs-start "$IT/scripts/init-premount/hc4-unlock"
install -D -m 755 initramfs-done "$IT/scripts/local-bottom/hc4-unlock"
chmod 700 /boot              # the initramfs now holds this board's half of the key
update-initramfs -u

echo
echo "On the server run 'docker compose run --rm hc4-unlock add-device' and paste this line."
echo "It is secret and is shown only once:"
echo
echo "hc4unlock1:$NAME:$(printf %s "$token" | sha256sum | cut -d' ' -f1):$there"

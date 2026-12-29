#!/bin/bash
# Add or remove phone approval on a running HC4. Run as root.
#   install.sh https://your.domain     add
#   install.sh update                  update the scripts, keep the keys
#   install.sh remove                  remove, including its disk key
# Works from a folder or straight from GitHub:
#   curl -fsSL <address of this file> | bash -s -- https://your.domain
# Your own passphrase and SSH unlock are not changed.
set -euo pipefail

RAW="${RAW:-https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/${REF:-main}/remote-unlock/hc4}"
SLOT=7                       # LUKS key slot used only for this
CONF=/etc/hc4-unlock
LIB=/usr/local/lib/hc4-unlock
IT=/etc/initramfs-tools
MAPPER="${MAPPER:-armbian-root}"
NAME="${NAME:-hc4}"
FILES=(client.sh initramfs-hook initramfs-start initramfs-done)

die() { echo "$*" >&2; exit 1; }
slot_used() { cryptsetup luksDump "$dev" | grep -qE "^  $SLOT: luks2"; }
random() { od -An -tx1 -N32 /dev/urandom | tr -d ' \n'; }

# Set $src to a folder with all files: next to this script, or downloaded
get_files() {
  local self="${BASH_SOURCE[0]:-}" file
  if [[ -f $self && -f $(dirname "$self")/client.sh ]]; then
    src=$(dirname "$self")
    return
  fi
  src=$(mktemp -d)
  trap 'rm -rf "$src"' EXIT
  for file in "${FILES[@]}"; do
    curl -fsSL "$RAW/$file" -o "$src/$file" || die "Cannot download $RAW/$file"
    sh -n "$src/$file" || die "Damaged download: $file"
  done
}

install_files() {
  install -D -m 755 "$src/client.sh" "$LIB/client.sh"
  install -D -m 755 "$src/initramfs-hook" "$IT/hooks/hc4-unlock"
  install -D -m 755 "$src/initramfs-start" "$IT/scripts/init-premount/hc4-unlock"
  install -D -m 755 "$src/initramfs-done" "$IT/scripts/local-bottom/hc4-unlock"
  rm -f "$IT/scripts/init-bottom/hc4-unlock"   # from an earlier version
  chmod 700 /boot            # the initramfs holds this board's half of the key
  update-initramfs -u
}

# Everything is in functions, so a broken download runs nothing
main() {
  [[ $EUID -eq 0 ]] || die "Run as root."
  local arg="${1:-}" url token here there
  [[ -n $arg ]] || die "Give the server address, for example https://your.domain, or: update, remove"

  if [[ $arg == update ]]; then
    [[ -e $CONF/config ]] || die "Not installed yet."
    get_files
    install_files
    echo "Updated."
    return
  fi

  # With 'curl | bash' stdin is this script, so ask for the passphrase on the terminal
  { : < /dev/tty; } 2>/dev/null || die "Run this in a terminal: it asks for your disk passphrase."
  dev=$(cryptsetup status "$MAPPER" | awk '$1 == "device:" {print $2}')
  [[ -b $dev ]] || die "Encrypted root $MAPPER not found."

  if [[ $arg == remove ]]; then
    if slot_used; then
      echo "Enter your own disk passphrase to remove the approval key."
      cryptsetup luksKillSlot "$dev" "$SLOT" < /dev/tty
    fi
    rm -rf "$CONF" "$LIB" "$IT/hooks/hc4-unlock" \
      "$IT/scripts/init-premount/hc4-unlock" "$IT/scripts/init-bottom/hc4-unlock" \
      "$IT/scripts/local-bottom/hc4-unlock"
    update-initramfs -u
    echo "Removed. On the server run: docker compose run --rm hc4-unlock remove-device $NAME"
    return
  fi

  [[ $arg =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?/?$ ]] || die "Use https://your.domain"
  [[ $NAME =~ ^[a-z0-9-]{1,32}$ ]] || die "NAME: use a-z, 0-9 and -"
  [[ ! -e $CONF/config ]] || die "Already installed. Use 'update', or 'remove' first."
  if slot_used; then die "LUKS key slot $SLOT is already in use."; fi
  [[ -e /usr/share/initramfs-tools/hooks/dropbear ]] || die "dropbear-initramfs is missing."
  url="${arg%/}/hc4-unlock"

  if ! command -v curl >/dev/null || [[ ! -e /etc/ssl/certs/ca-certificates.crt ]]; then
    apt-get update; apt-get install -y curl ca-certificates
  fi
  [[ $(curl -fsS --max-time 20 "$url/time") =~ ^[0-9]+$ ]] ||
    die "$url does not answer. Set up the server first."
  get_files

  umask 077
  token=$(random); here=$(random); there=$(random)
  echo "Enter your own disk passphrase to add the approval key."
  # The key is random, so a slow key derivation would only delay the boot
  cryptsetup luksAddKey --key-slot "$SLOT" --pbkdf pbkdf2 --pbkdf-force-iterations 1000 \
    "$dev" <(printf '%s%s' "$here" "$there") < /dev/tty

  mkdir -p "$CONF"
  printf 'URL=%s\nTOKEN=%s\nKEY_PART=%s\n' "$url" "$token" "$here" > "$CONF/config"
  install_files

  echo
  echo "On the server, in /opt/hc4-unlock, run"
  echo "  docker compose run --rm hc4-unlock add-device"
  echo "and paste this line. It is secret and is shown only once:"
  echo
  echo "hc4unlock1:$NAME:$(printf %s "$token" | sha256sum | cut -d' ' -f1):$there"
}

main "$@"

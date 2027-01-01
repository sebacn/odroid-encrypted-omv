#!/bin/bash
# Install OpenMediaVault 8 on an Odroid HC4 (or another 64-bit ARM board) with Debian 13.
# Run as root on the board. The HC2 has its own script, hc2/install-omv8.sh.
#
#   install-omv8.sh         install OpenMediaVault
#   install-omv8.sh image   only download the packages; build-hc4-image.sh uses this
set -euo pipefail

KEYRING=/usr/share/keyrings/openmediavault-archive-keyring.gpg
LIST=/etc/apt/sources.list.d/openmediavault.list   # OpenMediaVault replaces it with its own
CACHE=/var/cache/omv8                              # the packages, if the image has them
work=

die() { echo "$*" >&2; exit 1; }
installed() { [[ $(dpkg-query -W -f '${Status}' openmediavault 2>/dev/null) == "install ok installed" ]]; }

add_repository() {
  curl -fsSL https://packages.openmediavault.org/archive.key 2>/dev/null > "$work/key" ||
    curl -fsSL https://packages.openmediavault.io/archive.key > "$work/key"
  gpg --dearmor --yes --output "$KEYRING" "$work/key"
  echo "deb [arch=arm64 signed-by=$KEYRING] https://packages.openmediavault.org synchrony main" > "$LIST"
}

# For the image build. OpenMediaVault itself is not installed there: its setup needs the
# running board, and it creates a private SSH key.
prepare_image() {
  add_repository
  apt-get update || true
  mkdir -p "$CACHE/partial"
  apt-get install -y --no-install-recommends --download-only -o Dir::Cache::archives="$CACHE" openmediavault
  compgen -G "$CACHE/openmediavault_*.deb" > /dev/null || die "OpenMediaVault was not downloaded."
  rm -f "$LIST" "$KEYRING"      # the board adds them again
}

# Everything runs from main(), so a download that is cut off does nothing.
main() {
  [[ $EUID -eq 0 ]] || die "Run as root."
  [[ $(dpkg --print-architecture) == arm64 ]] || die "This is only for 64-bit ARM. The HC2 has its own script."
  # shellcheck source=/dev/null
  [[ $(. /etc/os-release; echo "$VERSION_CODENAME") == trixie ]] || die "This needs Debian 13 (trixie)."
  ! installed || die "OpenMediaVault is already installed."
  export DEBIAN_FRONTEND=noninteractive APT_LISTCHANGES_FRONTEND=none LANG=C.UTF-8
  work=$(mktemp -d); trap 'rm -rf "$work"; sync' EXIT

  apt-get update || true        # one unreachable repository must not stop the others
  apt-get install -y --no-install-recommends ca-certificates curl gnupg eatmydata
  if [[ ${1:-} == image ]]; then
    prepare_image
    return 0
  fi

  echo "Do not switch the board off until this is finished. After a power cut, write the card again."
  add_repository
  apt-get update || true
  local cache=()
  [[ ! -d $CACHE ]] || cache=(-o Dir::Cache::archives="$CACHE")
  # Packages are written to the card in many small, safe steps, and a slow card needs up to
  # a second for each. eatmydata skips the waiting, and sync saves everything at the end.
  eatmydata apt-get install -y --no-install-recommends "${cache[@]}" \
    -o DPkg::Options::=--force-confdef -o DPkg::Options::=--force-confold openmediavault
  eatmydata omv-confdbadm populate
  eatmydata omv-salt deploy run hosts
  rm -rf "$CACHE"
  echo "Saving everything to the card ..."
  sync
  echo
  echo "OpenMediaVault $(dpkg-query -W -f '${Version}' openmediavault) is installed. Reboot, then open http://$(hostname -I | awk '{print $1}')"
  echo "Log in as admin / openmediavault and change the password."
}

main "$@"

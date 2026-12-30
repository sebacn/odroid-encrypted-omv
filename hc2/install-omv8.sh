#!/bin/bash
# UNOFFICIAL: install OpenMediaVault 8 on a 32-bit ARM board with Debian 13, such as
# the Odroid HC2. Run as root on the board, never on the HC4 or another 64-bit board.
#
# OpenMediaVault itself is not tied to a processor. Only two of its packages have no
# 32-bit version: Salt with its Python modules, and the PHP module for logins. This
# script builds both on the board and installs the rest from OpenMediaVault's own
# repository. OpenMediaVault's developers do not support this.
#
#   install-omv8.sh            install, or update the two packages built here
#   install-omv8.sh packages   build and install only those two packages
set -euo pipefail

SALT=3008.1                  # the version in OpenMediaVault's repository
SALT_SHA256=69b7f73e1c31ec88cfec2a9bbd566c7fce008ddaab9a269be317cf7b26f68ffc
OMV_SALT=8.1.0
PAM=2.2.5
PAM_COMMIT=bab7e8f764a7a93a495a32e1b35bff7058c01a86
REV=1                        # raise after changing how the packages are built
TREE=/opt/saltstack/salt     # OpenMediaVault expects Salt here
KEYRING=/usr/share/keyrings/openmediavault-archive-keyring.gpg
work=

die() { echo "$*" >&2; exit 1; }
have() { [[ $(dpkg-query -W -f '${Status} ${Version}' "$1" 2>/dev/null) == "install ok installed $2" ]]; }

# Python libraries that Salt and OpenMediaVault's Salt modules use, from Debian
LIBS=(python3 python3-cached-property python3-certifi python3-click python3-croniter
  python3-cryptography python3-dateutil python3-distro python3-git python3-gnupg python3-jinja2
  python3-jmespath python3-looseversion python3-lxml python3-markupsafe python3-more-itertools
  python3-msgpack python3-natsort python3-netaddr python3-openssl python3-packaging python3-psutil
  python3-pycryptodome python3-pyudev python3-requests python3-setproctitle python3-tornado
  python3-truststore python3-urllib3 python3-xxhash python3-yaml python3-zmq)
TOOLS=(python3-venv python3-pip python3-setuptools python3-wheel build-essential php8.4-dev
  libpam0g-dev git ca-certificates curl gnupg)

control() {  # name, version, depends, provides, description
  cat <<EOF
Package: $1
Version: $2
Architecture: armhf
Maintainer: odroid-hc4-encrypted-omv (unofficial)
Depends: $3
${4:+Provides: $4
}Section: admin
Priority: optional
Description: $5
 Built on this board, because OpenMediaVault has no 32-bit version of it.
EOF
}

build_salt() {
  local pkg="$work/salt" version="$OMV_SALT+armhf$REV" libs
  have openmediavault-salt "$version" && { echo "Salt is up to date."; return; }
  echo "Building Salt $SALT ..."
  echo "salt==$SALT --hash=sha256:$SALT_SHA256" > "$work/requirements.txt"
  rm -rf "$TREE"
  # Uses Debian's Python and libraries, so Debian keeps those up to date
  python3 -m venv --system-site-packages --without-pip "$TREE"
  python3 -m pip --python "$TREE/bin/python3" install --quiet --no-cache-dir --no-deps --no-binary :all: \
    --no-build-isolation --require-hashes -r "$work/requirements.txt"
  "$TREE/bin/salt-call" --version

  mkdir -p "$pkg/DEBIAN" "$pkg$(dirname "$TREE")" "$pkg/usr/bin" "$pkg/etc/salt/minion.d" \
    "$pkg/etc/salt/pki/minion" "$pkg/var/cache/salt/minion" "$pkg/var/log/salt"
  cp -a "$TREE" "$pkg$TREE"
  find "$pkg$TREE" -name __pycache__ -prune -exec rm -rf {} +
  ln -s "$TREE/bin/salt-call" "$pkg/usr/bin/salt-call"
  libs=$(printf '%s, ' "${LIBS[@]}")
  control openmediavault-salt "$version" "${libs%, }" \
    "salt-common (= $SALT), salt-minion (= $SALT)" "Salt $SALT for OpenMediaVault on 32-bit ARM" \
    > "$pkg/DEBIAN/control"
  dpkg-deb --root-owner-group -b "$pkg" "$work/salt.deb" > /dev/null
  dpkg -i "$work/salt.deb"
}

build_pam() {
  local pkg="$work/pam" src="$work/pam-src" version="$PAM-1+armhf$REV" api
  have php-pam "$version" && { echo "The PHP module is up to date."; return; }
  echo "Building the PHP module for logins ..."
  git init -q "$src"
  git -C "$src" fetch -q --depth 1 https://github.com/amishmm/php-pam "$PAM_COMMIT"
  git -C "$src" checkout -q FETCH_HEAD
  (cd "$src" && phpize && ./configure --with-pam=/usr && make -j"$(nproc)") > "$work/pam.log" 2>&1 ||
    { tail -20 "$work/pam.log" >&2; die "The PHP module did not build."; }
  api=$(php-config8.4 --phpapi)
  install -D -m 644 "$src/modules/pam.so" "$pkg/usr/lib/php/$api/pam.so"
  install -d "$pkg/etc/php/8.4/mods-available" "$pkg/DEBIAN"
  printf '; configuration for php pam module\n; priority=20\nextension=pam.so\n' \
    > "$pkg/etc/php/8.4/mods-available/pam.ini"
  echo /etc/php/8.4/mods-available/pam.ini > "$pkg/DEBIAN/conffiles"
  # shellcheck disable=SC2016  # $1 belongs to the package script
  printf '#!/bin/sh\nset -e\n[ "$1" != configure ] || phpenmod pam\n' > "$pkg/DEBIAN/postinst"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nset -e\n[ "$1" != remove ] || phpdismod pam\n' > "$pkg/DEBIAN/prerm"
  chmod 755 "$pkg/DEBIAN/postinst" "$pkg/DEBIAN/prerm"
  control php-pam "$version" "phpapi-$api, libpam0g, libc6" "" "PAM module for PHP 8.4 on 32-bit ARM" \
    > "$pkg/DEBIAN/control"
  dpkg-deb --root-owner-group -b "$pkg" "$work/pam.deb" > /dev/null
  dpkg -i "$work/pam.deb"
}

add_repository() {
  curl -fsSL https://packages.openmediavault.org/archive.key 2>/dev/null > "$work/key" ||
    curl -fsSL https://packages.openmediavault.io/archive.key > "$work/key"
  gpg --dearmor --yes --output "$KEYRING" "$work/key"
  mkdir -p /etc/apt/mirrors
  # OpenMediaVault replaces this file with its own version later
  [[ -e /etc/apt/mirrors/openmediavault.txt ]] || printf '%s\tpriority:%s\n' \
    https://packages.openmediavault.org/ 1 https://packages.openmediavault.io/ 2 \
    https://openmediavault.github.io/packages/ 3 > /etc/apt/mirrors/openmediavault.txt
  # There is no 32-bit index. The 64-bit one also lists the packages for all processors,
  # and apt installs only those here. A separate file, because OpenMediaVault writes its own.
  echo "deb [arch=arm64 signed-by=$KEYRING] mirror+file:/etc/apt/mirrors/openmediavault.txt synchrony main" \
    > /etc/apt/sources.list.d/openmediavault-32bit.list
}

# Everything runs from main(), so a download that is cut off does nothing.
main() {
  [[ $EUID -eq 0 ]] || die "Run as root."
  [[ $(dpkg --print-architecture) == armhf ]] ||
    die "This is only for 32-bit ARM. On the HC4 use: armbian-config --cmd OMV001"
  # shellcheck source=/dev/null
  [[ $(. /etc/os-release; echo "$VERSION_CODENAME") == trixie ]] || die "This needs Debian 13 (trixie)."
  export DEBIAN_FRONTEND=noninteractive APT_LISTCHANGES_FRONTEND=none LANG=C.UTF-8
  work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

  apt-get update || true     # OpenMediaVault's own list has no 32-bit index, which is only a notice
  apt-get install -y --no-install-recommends "${LIBS[@]}" "${TOOLS[@]}"
  build_salt
  build_pam
  [[ ${1:-} != packages ]] || return 0

  add_repository
  apt-get update || true
  apt-get install -y --no-install-recommends \
    -o DPkg::Options::=--force-confdef -o DPkg::Options::=--force-confold openmediavault
  omv-confdbadm populate
  omv-salt deploy run hosts
  echo
  echo "OpenMediaVault $(dpkg-query -W -f '${Version}' openmediavault) is installed. Reboot, then open http://$(hostname -I | awk '{print $1}')"
  echo "Log in as admin / openmediavault and change the password."
}

main "$@"

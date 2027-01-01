#!/bin/bash
# Build a Debian 13 image for the Odroid HC4 with an encrypted Btrfs root (LUKS2)
# and SSH unlock at boot. Uses Armbian's official build system.
#
# Run as root on an x86_64 or arm64 PC or VM with Debian 13 or Ubuntu 24.04/26.04,
# about 50 GB free disk space and 8 GB RAM. Windows: WSL2 with Ubuntu 24.04 works
# the same way. Not in WSL1, Docker or LXC.
#
# Usage: ./build-hc4-image.sh ~/.ssh/id_ed25519.pub
#
# OMV=yes also downloads OpenMediaVault 8 into the image, for a faster install on the HC4.
set -euo pipefail

PUBKEY="${1:?Give your SSH public key file, for example ~/.ssh/id_ed25519.pub}"
WORK="${WORK:-/opt/armbian-build}"
ARMBIAN_BRANCH="${ARMBIAN_BRANCH:-v26.11}"      # Armbian's stable release branch
PORT="${PORT:-2022}"                            # SSH port for unlocking at boot
OMV="${OMV:-no}"                                # yes: prepare OpenMediaVault in the image
SOURCE=$(dirname "$(realpath "$0")")

[[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
[[ "$(realpath -m "$WORK")" != /mnt/[a-z]/* ]] || {
  echo "Build inside Linux, for example /opt, not on a Windows drive." >&2; exit 1; }

# Tools this script needs itself
need=()
command -v git >/dev/null || need+=(git)
command -v ssh-keygen >/dev/null || need+=(openssh-client)
command -v modprobe >/dev/null || need+=(kmod)
command -v qemu-aarch64-static >/dev/null || [[ $(uname -m) == aarch64 ]] || need+=(qemu-user-static)
[[ $OMV != yes ]] || command -v curl >/dev/null || need+=(curl)
if (( ${#need[@]} )); then apt-get update; apt-get install -y "${need[@]}"; fi

ssh-keygen -l -f "$PUBKEY" >/dev/null || { echo "Not an SSH public key: $PUBKEY" >&2; exit 1; }
if grep -q 'PRIVATE KEY' "$PUBKEY"; then echo "That is a private key. Use the .pub file." >&2; exit 1; fi
PUBKEY=$(realpath "$PUBKEY")

# The build must be able to open encrypted Btrfs disks
if [[ -z "${SKIP_DM_CHECK:-}" ]]; then
  for m in dm_crypt btrfs; do
    modprobe "$m" || { echo "This kernel has no $m. In WSL, run 'wsl --update' in PowerShell." >&2; exit 1; }
  done
fi

# The build runs ARM programs. WSL may not register the emulator, so do it here.
bf=/proc/sys/fs/binfmt_misc
if [[ $(uname -m) != aarch64 && ! -e $bf/qemu-aarch64 ]]; then
  [[ -e $bf/register ]] || mount -t binfmt_misc binfmt_misc $bf
  cat /usr/lib/binfmt.d/qemu-aarch64.conf > $bf/register
fi

[[ -d "$WORK/.git" ]] || git clone --depth 1 --branch "$ARMBIAN_BRANCH" https://github.com/armbian/build "$WORK"
cd "$WORK"
mkdir -p userpatches
install -m 600 "$PUBKEY" userpatches/dropbear_authorized_keys

# The packages only. OpenMediaVault's setup needs the running HC4.
options=()
if [[ $OMV == yes ]]; then
  omv="$WORK/userpatches/hc4-omv"
  mkdir -p "$omv" userpatches/extensions
  if [[ -f "$SOURCE/hc4/install-omv8.sh" ]]; then
    cp "$SOURCE/hc4/install-omv8.sh" "$omv/install-omv8.sh"
  else
    curl -fsSL -o "$omv/install-omv8.sh" \
      https://raw.githubusercontent.com/sebacn/odroid-hc-encrypted-omv/main/hc4/install-omv8.sh
  fi
  cat > userpatches/extensions/hc4-omv.sh <<'EOF'
function post_repo_customize_image__hc4_omv() {
	display_alert "Preparing OpenMediaVault 8" "packages only" "info"
	run_host_command_logged install -m 755 "${USERPATCHES_PATH}/hc4-omv/install-omv8.sh" "${SDCARD}/usr/local/sbin/install-omv8.sh"
	chroot_sdcard /usr/local/sbin/install-omv8.sh image
}
EOF
  options+=(ENABLE_EXTENSIONS=hc4-omv)
fi

# A temporary passphrase: Armbian may write its settings to the build log.
# You replace it with your own on the HC4 after the first boot.
TEMP_PASS="${TEMP_PASS:-change-me-now}"

./compile.sh build \
  PREFER_DOCKER=no \
  BOARD=odroidhc4 BRANCH=current RELEASE=trixie \
  BUILD_MINIMAL=yes BUILD_DESKTOP=no KERNEL_CONFIGURE=no \
  ROOTFS_TYPE=btrfs BTRFS_COMPRESSION=zstd BOOTSIZE=512 \
  CRYPTROOT_ENABLE=yes CRYPTROOT_PASSPHRASE="$TEMP_PASS" \
  CRYPTROOT_SSH_UNLOCK=yes CRYPTROOT_SSH_UNLOCK_PORT="$PORT" \
  "${options[@]}"

echo
echo "Image: $(find "$WORK/output/images" -name "*.img*" ! -name "*.sha" ! -name "*.txt" -printf "%T@ %p\n" | sort -rn | head -1 | cut -d" " -f2-)"
echo "Temporary disk passphrase: $TEMP_PASS   (change it on the HC4)"
[[ $OMV != yes ]] || echo "To install OpenMediaVault, run on the HC4: install-omv8.sh"

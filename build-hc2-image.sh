#!/bin/bash
# Build a Debian 13 image for the Odroid HC2 (also HC1 and XU4) with an encrypted Btrfs root (LUKS2)
# and SSH unlock at boot. Uses Armbian's official build system.
#
# Run as root on an x86_64 or arm64 PC or VM with Debian 13 or Ubuntu 24.04/26.04,
# about 50 GB free disk space and 8 GB RAM. Windows: WSL2 with Ubuntu 24.04 works
# the same way. Not in WSL1, Docker or LXC.
#
# The HC4 has its own script, build-hc4-image.sh. Both can use the same Armbian checkout.
#
# Usage: ./build-hc2-image.sh ~/.ssh/id_ed25519.pub
#
# OMV=yes also prepares OpenMediaVault 8: this PC builds the two packages it lacks for 32-bit,
# and the image gets them and OpenMediaVault's downloads, but no compilers.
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
command -v qemu-arm-static >/dev/null || need+=(qemu-user-static)
if [[ $OMV == yes ]]; then
  command -v debootstrap >/dev/null || need+=(debootstrap)
  command -v curl >/dev/null || need+=(curl)
  [[ -e /usr/share/keyrings/debian-archive-keyring.gpg ]] || need+=(debian-archive-keyring)
fi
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
if [[ $(uname -m) != aarch64 && ! -e $bf/qemu-arm ]]; then
  [[ -e $bf/register ]] || mount -t binfmt_misc binfmt_misc $bf
  cat /usr/lib/binfmt.d/qemu-arm.conf > $bf/register
fi

[[ -d "$WORK/.git" ]] || git clone --depth 1 --branch "$ARMBIAN_BRANCH" https://github.com/armbian/build "$WORK"
cd "$WORK"
mkdir -p userpatches
install -m 600 "$PUBKEY" userpatches/dropbear_authorized_keys

# The HC2's boot script loads this image at 0x42000000 and the device tree at 0x44000000.
# A larger one would be overwritten and the board would not start.
mkdir -p userpatches/extensions
cat > userpatches/extensions/hc2-initrd-size.sh <<'EOF'
function pre_umount_final_image__hc2_initrd_size() {
	declare -i size
	size=$(stat -L -c %s "${MOUNT}/boot/uInitrd")
	display_alert "Startup image" "$((size / 1048576)) MB of at most 32 MB" "info"
	((size <= 30 * 1048576)) || exit_with_error "Startup image too large for the HC2" "$((size / 1048576)) MB"
}
EOF

# OpenMediaVault's two missing packages, built here in a temporary 32-bit Debian system.
# They are kept and used again until install-omv8.sh changes.
extensions=hc2-initrd-size
omv_root=
remove_omv_root() {
  [[ -n $omv_root ]] || return 0
  ! mountpoint -q "$omv_root/proc" || umount "$omv_root/proc"
  rm -rf --one-file-system "$omv_root"
  omv_root=
}
if [[ $OMV == yes ]]; then
  omv="$WORK/userpatches/hc2-omv"
  mkdir -p "$omv"
  if [[ -f "$SOURCE/hc2/install-omv8.sh" ]]; then
    cp "$SOURCE/hc2/install-omv8.sh" "$omv/install-omv8.sh"
  else
    curl -fsSL -o "$omv/install-omv8.sh" \
      https://raw.githubusercontent.com/sebacn/odroid-hc-encrypted-omv/main/hc2/install-omv8.sh
  fi
  if ! (cd "$omv" && sha256sum --quiet -c built.sha256) 2>/dev/null; then
    echo "Building OpenMediaVault's two missing packages on this PC ..."
    rm -f "$omv"/*.deb "$omv/built.sha256"
    trap remove_omv_root EXIT
    omv_root=$(mktemp -d /var/tmp/hc2-omv.XXXXXX)
    chmod 755 "$omv_root"
    debootstrap --arch=armhf --variant=minbase \
      --keyring=/usr/share/keyrings/debian-archive-keyring.gpg trixie "$omv_root" http://deb.debian.org/debian
    cp /etc/resolv.conf "$omv_root/etc/resolv.conf"
    cp "$omv/install-omv8.sh" "$omv_root/root/"
    mkdir "$omv_root/root/debs"
    mount -t proc proc "$omv_root/proc"
    chroot "$omv_root" /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
      bash /root/install-omv8.sh debs /root/debs
    cp "$omv_root"/root/debs/*.deb "$omv/"
    remove_omv_root
    (cd "$omv" && sha256sum install-omv8.sh ./*.deb > built.sha256)
  fi
  cat > userpatches/extensions/hc2-omv.sh <<'EOF'
function post_repo_customize_image__hc2_omv() {
	display_alert "Preparing OpenMediaVault 8" "without compilers" "info"
	run_host_command_logged cp -r "${USERPATCHES_PATH}/hc2-omv" "${SDCARD}/root/hc2-omv"
	chroot_sdcard bash /root/hc2-omv/install-omv8.sh image /root/hc2-omv
	run_host_command_logged install -m 755 "${USERPATCHES_PATH}/hc2-omv/install-omv8.sh" "${SDCARD}/usr/local/sbin/install-omv8.sh"
	run_host_command_logged rm -rf "${SDCARD}/root/hc2-omv"
}
EOF
  extensions+=,hc2-omv
fi

# A temporary passphrase: Armbian may write its settings to the build log.
# You replace it with your own on the HC2 after the first boot.
TEMP_PASS="${TEMP_PASS:-change-me-now}"

# Adiantum is the faster cipher on processors without AES instructions, like this one.
# The kernel of the build PC must support it too, and the one in WSL2 does not.
if modprobe -q adiantum; then
  cipher=xchacha12,aes-adiantum-plain64 key_size=256
else
  cipher=aes-xts-plain64 key_size=512
  echo "This kernel has no Adiantum. Using AES: just as secure, but slower on the HC2."
fi

./compile.sh build \
  PREFER_DOCKER=no \
  BOARD=odroidxu4 BRANCH=current RELEASE=trixie \
  BUILD_MINIMAL=yes BUILD_DESKTOP=no KERNEL_CONFIGURE=no \
  ROOTFS_TYPE=btrfs BTRFS_COMPRESSION=zstd BOOTSIZE=512 \
  CRYPTROOT_ENABLE=yes CRYPTROOT_PASSPHRASE="$TEMP_PASS" \
  CRYPTROOT_SSH_UNLOCK=yes CRYPTROOT_SSH_UNLOCK_PORT="$PORT" \
  CRYPTROOT_CIPHER="$cipher" CRYPTROOT_KEY_SIZE="$key_size" \
  ENABLE_EXTENSIONS="$extensions"

echo
echo "Image: $(find "$WORK/output/images" -iname "*odroidxu4*.img*" ! -name "*.sha" ! -name "*.txt" -printf "%T@ %p\n" | sort -rn | head -1 | cut -d" " -f2-)"
echo "Temporary disk passphrase: $TEMP_PASS   (change it on the HC2)"
[[ $OMV != yes ]] || echo "To install OpenMediaVault, run on the HC2: install-omv8.sh"

#!/bin/bash
# Limit this WSL2 system to one Windows folder, install hc-build and add the user
# "builder", who may start the two builds but has no other root rights.
# Use a WSL2 system that is only for these builds: it can no longer open other
# Windows folders or start Windows programs afterwards.
#
# Usage, as root: setup.sh 'E:\hc-images' /mnt/c/Users/YOU/.ssh/id_ed25519.pub
set -euo pipefail

FOLDER="${1:?Give the Windows folder for images and logs, for example 'E:\\hc-images'}"
PUBKEY="${2:?Give your SSH public key file}"
HERE=$(cd "$(dirname "$0")" && pwd)
MOUNT=/mnt/hc-images

[[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
grep -qi microsoft /proc/version || { echo "This is not WSL2." >&2; exit 1; }
[[ "$FOLDER" =~ ^[A-Za-z]:[\\/][^\\/] ]] || { echo "Give a folder, not a whole drive: $FOLDER" >&2; exit 1; }
# builder must not be able to change what root runs
[[ -z $(find "$HERE/.." -maxdepth 2 -not -path "*/.git/*" \( -not -user root -o -perm /022 \) -not -type l -print -quit) ]] || {
  echo "All files of the repository must belong to root and be writable only by root." >&2; exit 1; }
[[ "$HERE" != /mnt/[a-z]/* ]] || { echo "Clone the repository inside Linux, not on a Windows drive." >&2; exit 1; }
if grep -q 'PRIVATE KEY' "$PUBKEY"; then echo "That is a private key. Use the .pub file." >&2; exit 1; fi
ssh-keygen -l -f "$PUBKEY" >/dev/null

# Create the folder, and check that it can be mounted, before changing any setting
source=${FOLDER//\\//}
mkdir -p "$MOUNT"
if ! mountpoint -q "$MOUNT"; then
  mount -t drvfs "$source" "$MOUNT" || { echo "Cannot open $FOLDER. Create it in Windows first." >&2; exit 1; }
fi

[[ "$PUBKEY" -ef /etc/hc-build-board.pub ]] || install -m 644 "$PUBKEY" /etc/hc-build-board.pub
install -m 755 "$HERE/hc-build" /usr/local/sbin/hc-build
cat > /etc/hc-build.conf <<CONF
REPO=$(dirname "$HERE")
KEY=/etc/hc-build-board.pub
OUT=$MOUNT
OUT_IS_MOUNT=yes
CONF

id builder >/dev/null 2>&1 || useradd --create-home --shell /bin/bash builder    # no password
# Exactly these two commands. sudo also drops environment variables that could redirect them.
sudoers=$(mktemp)
echo "builder ALL=(root) NOPASSWD: /usr/local/sbin/hc-build hc4, /usr/local/sbin/hc-build hc2" > "$sudoers"
visudo -cqf "$sudoers"
install -m 440 "$sudoers" /etc/sudoers.d/hc-build
rm -f "$sudoers"

[[ -e /etc/wsl.conf.before-hc-build || ! -e /etc/wsl.conf ]] || cp /etc/wsl.conf /etc/wsl.conf.before-hc-build
[[ -e /etc/fstab.before-hc-build || ! -e /etc/fstab ]] || cp /etc/fstab /etc/fstab.before-hc-build
cat > /etc/wsl.conf <<'CONF'
[boot]
systemd=true

[user]
default=builder

# Do not mount the Windows drives. Only the folder in /etc/fstab is visible.
[automount]
enabled=false
mountFsTab=true

# Do not start Windows programs from here
[interop]
enabled=false
appendWindowsPath=false
CONF
cat > /etc/fstab <<CONF
# The only Windows folder this system may see. Only root writes to it: builder could
# otherwise place links there that the build follows.
${source// /\\040} $MOUNT drvfs rw,noatime,nosuid,nodev,noexec,uid=0,gid=0,umask=022 0 0
CONF

echo "Done. Now restart this system from PowerShell:  wsl --terminate $WSL_DISTRO_NAME"

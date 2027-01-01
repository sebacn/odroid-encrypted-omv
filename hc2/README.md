# Odroid HC2: encrypted Debian 13 with OpenMediaVault 8

The same idea as for the HC4: an encrypted Btrfs root that you unlock over SSH at boot. It should also fit the HC1 and XU4, which use the same Armbian image.

**Status:** not yet built as a complete image or started on a real HC2. OpenMediaVault 8 was installed and started in an emulated 32-bit Debian 13 machine: services, web login and applying settings worked.

**OpenMediaVault 8 does not officially support this board.** The HC2 is 32-bit, and OpenMediaVault 8 is made for 64-bit only. `install-omv8.sh` builds the two missing packages (Salt and a PHP module) on the board and takes everything else from OpenMediaVault's own repository. An OpenMediaVault update can need a newer version of these two. Then apt keeps the old OpenMediaVault until this script is updated too. Don't ask OpenMediaVault's developers for help with it, and keep a backup of your data.

## Differences from the HC4

- One SATA disk, so no RAID. Btrfs finds damaged files, but cannot repair them from a second disk.
- The processor has no AES instructions, so the root uses the faster Adiantum cipher if the build PC's kernel supports it. WSL2's kernel does not. There the root uses AES, like the HC4: just as secure, but slower on this board.
- No Petitboot, so no button to hold.
- The startup image (`uInitrd`) must stay below 32 MB. The build checks this.

## Build

On the same PC or WSL2 system as for the HC4. Both can share `/opt/armbian-build`, but don't build them at the same time.

    curl -fsSLO https://raw.githubusercontent.com/sebacn/odroid-hc-encrypted-omv/main/build-hc2-image.sh
    sudo bash build-hc2-image.sh ~/.ssh/id_ed25519.pub 2>&1 | tee build-hc2.log

## First boot

1. Disconnect the data disk. Write the image to a microSD card and start the HC2 with it.
2. Unlock with the temporary passphrase `change-me-now`:

       ssh -p 2022 root@HC2_IP

3. Connect on port 22 and finish Armbian's first login (`root` / `1234`).
4. Set your own long passphrase, before connecting the data disk:

       DEV=$(blkid -t TYPE=crypto_LUKS -o device)
       cryptsetup luksChangeKey --pbkdf pbkdf2 "$DEV"
       reboot

5. If `df -h /` still shows a small root: `btrfs filesystem resize max /`
6. Install OpenMediaVault 8, as root. Not with `armbian-config`, which cannot do this on 32-bit:

       curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc-encrypted-omv/main/hc2/install-omv8.sh | bash

7. Reboot, open `http://HC2_IP`, log in as `admin` / `openmediavault` and change the password.
8. Once it works, delete every copy of the image. It contains the disk's encryption key.

**Doesn't appear on the network?** [Turn on the serial log](../serial-log/README.md). The HC2's serial port uses 1.8 V, so an adapter for the HC4 can damage it.

After each kernel update, check that the startup image is below 32 MB before you reboot:

    ls -lhL /boot/uInitrd

A `configured multiple times` warning from apt is harmless.

## Phone approval and data disk

These use the HC4's scripts, which are not tested on the HC2:

- [Phone approval](../remote-unlock/README.md): install it with its own name, `NAME=hc2`, after `|` and before `bash`. It makes the startup image larger, so check its size as above before you reboot.
- The data disk: the LUKS plugin comes from omv-extras, which has no 32-bit list either. Not solved here yet.

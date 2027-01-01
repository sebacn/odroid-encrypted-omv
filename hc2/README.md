# Odroid HC2: encrypted Debian 13 with OpenMediaVault 8

The same idea as for the HC4: an encrypted Btrfs root that you unlock over SSH at boot. It should also fit the HC1 and XU4, which use the same Armbian image.

**Status:** built on WSL2, booted and unlocked over SSH on a real board of this family (marked `XU4S`). OpenMediaVault 8.11 installs there, its login page opens, and the board restarts and unlocks afterwards, also after a kernel update (6.6.162 to 6.6.166). Data disks and phone approval are not tested yet.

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

**Faster OpenMediaVault install:** add `OMV=yes`. On the HC2 alone, the install took almost two hours, because the board compiles two packages itself.

    sudo OMV=yes bash build-hc2-image.sh ~/.ssh/id_ed25519.pub 2>&1 | tee build-hc2.log

The PC then builds the two packages in a temporary Debian system. The image gets the finished packages and OpenMediaVault's downloads, but no compilers. OpenMediaVault itself is still installed on the HC2, because its setup needs the running board and creates a private SSH key, which must not be the same on every board.

On a real board, OpenMediaVault 8.11 then installed in **7 minutes 45 seconds**, without compiling anything. The card matters a lot. An earlier version of the installer, which waited for every write, took 2 hours 20 minutes on a slow card from 2010. To test a card, run this on the HC2. The fast card needed 0.4 seconds, the slow one 46:

    python3 -c 'import os,time
    f=os.open("/root/.wtest",os.O_CREAT|os.O_WRONLY); a=time.time()
    for i in range(50): os.write(f,b"x"*4096); os.fsync(f)
    print(round(time.time()-a,2),"s"); os.close(f); os.remove("/root/.wtest")'

## First boot

1. Disconnect the data disk. Write the image to a microSD card, best one marked A1 or A2 (made for many small writes), and start the HC2 with it.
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

   If you built the image with `OMV=yes`, run this instead: `install-omv8.sh`

   **Don't switch the HC2 off before it says that OpenMediaVault is installed.** To be faster, it saves everything to the card only at the end. After a power cut, write the image again.

   Without a data disk, `systemctl --failed` lists `smartmontools` until the next restart, because it finds no disk to check.

7. Reboot, open `http://HC2_IP`, log in as `admin` / `openmediavault` and change the password.
8. Once it works, delete every copy of the image. It contains the disk's encryption key.

**Doesn't appear on the network?** [Turn on the serial log](../serial-log/README.md). The HC2's serial port uses 1.8 V, so an adapter for the HC4 can damage it.

After each kernel update, check that the startup image is below 32 MB before you reboot:

    ls -lhL /boot/uInitrd

A `configured multiple times` warning from apt is harmless.

**An update fails with `404 Not Found` for an Armbian package?** The HC2 may still use an old package list. Delete only Armbian's saved lists, download them again and repeat the update. Continue if it has nothing to remove:

    rm -f /var/lib/apt/lists/*armbian*
    apt-get update
    apt-get -V dist-upgrade

## Snapshots don't work

Armbian takes a snapshot of the root at each start and before and after package changes. If `systemctl --failed` shows `snapper-boot.service`, look at its configuration:

    ls -l /etc/snapper/configs/root

If it has 0 bytes, it was not saved completely, for example because the power was cut during the first start. Armbian does not repair it. As root:

    [ -s /etc/snapper/configs/root ] || cp /usr/share/snapper/config-templates/default /etc/snapper/configs/root
    chmod 640 /etc/snapper/configs/root
    /usr/lib/armbian-snapshots/setup
    snapper --no-dbus -c root set-config TIMELINE_CREATE=no NUMBER_MIN_AGE=0 NUMBER_LIMIT=2-10 NUMBER_LIMIT_IMPORTANT=2-5 FREE_LIMIT=0.2
    systemctl restart snapperd
    systemctl start snapper-boot
    snapper list

The list should show a snapshot named `boot`. Always use `reboot` or `poweroff` instead of pulling the plug.

## Phone approval and data disk

These use the HC4's scripts, which are not tested on the HC2:

- [Phone approval](../remote-unlock/README.md): install it with its own name, `NAME=hc2`, after `|` and before `bash`. It makes the startup image larger, so check its size as above before you reboot.
- The data disk: the LUKS plugin comes from omv-extras, which has no 32-bit list either. Not solved here yet.

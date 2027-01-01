# Build in a restricted WSL2 system

A WSL2 system normally reads and writes all your Windows drives and can start Windows programs. This sets up a separate one, only for these builds, that sees **one** Windows folder. Images and logs go there. You work as the user `builder`, who can start the two builds and has no other root rights.

| | Normal WSL2 | This setup |
|---|---|---|
| Windows drives | all, read and write | one folder |
| Start Windows programs | yes | no |
| Your user | can become root | `builder`: only `sudo hc-build hc4` and `sudo hc-build hc2` |
| Internet and your network | yes | yes |

**This is not a full security boundary.** `builder` cannot mount a Windows drive with the normal tools. Two gaps remain. WSL2's own internal connections to Windows are open to every user, also to `builder`; whether they can be used to open files is not known. And the build itself must run as root, for its disk images and encryption, and root in WSL2 can mount one again. So you still trust this repository, Armbian and the packages they download. Windows can always open all files in the WSL2 system and become root in it with `-u root`. For code you do not trust, use a separate PC or a full VM.

## Set up

In PowerShell, not as administrator. You need WSL 2.4.4 or later (`wsl --version`), and about 50 GB free on the drive in `--location`. Change the drive and `YOU`.

1. Create an SSH key if you don't have one: `ssh-keygen -t ed25519`
2. Create the folder and a new Ubuntu 24.04. Your other WSL2 systems are not changed:

       mkdir E:\hc-images
       wsl --install -d Ubuntu-24.04 --name hc-build --location E:\WSL\hc-build --no-launch

3. Get this repository and apply the restrictions. Only your **public** key is copied:

       wsl -d hc-build -u root --cd /root --exec git clone https://github.com/sebacn/odroid-hc-encrypted-omv.git
       wsl -d hc-build -u root --cd /root/odroid-hc-encrypted-omv --exec bash wsl2/setup.sh E:\hc-images /mnt/c/Users/YOU/.ssh/id_ed25519.pub
       wsl --terminate hc-build

4. Check it. The first command must list only `/mnt/hc-images` and `/usr/lib/wsl/drivers` (graphics drivers, read-only). The other two must fail:

       wsl -d hc-build --cd / --exec findmnt -t 9p,drvfs,virtiofs -o TARGET,SOURCE
       wsl -d hc-build --cd / --exec mount -t drvfs C: /mnt
       wsl -d hc-build --cd / --exec sudo -n mount -t drvfs C: /mnt

## Build

One at a time. Keep the window open and the PC awake:

    wsl -d hc-build --cd / --exec sudo hc-build hc4
    wsl -d hc-build --cd / --exec sudo hc-build hc2

To prepare OpenMediaVault in the image ([HC4](../README.md#build), [HC2](../hc2/README.md#build)), add the line `OMV=yes` to `/etc/hc-build.conf` as root.

Each build makes its own folder, for example `E:\hc-images\hc4-20261231-174000`, with the image, its checksum, `build.log`, Armbian's detailed logs and `summary.txt`. A failed build keeps its logs there too.

**The image contains the disk's encryption key.** Do not put the folder in OneDrive or another synced or shared place, and delete the images once the board works.

## Update or remove

The builds use the copy of this repository in `/root`, which `builder` cannot change. As root, get a new version, then run `setup.sh` again if `wsl2/` changed. The Windows drives are hidden now, so use the key that was copied:

    wsl -d hc-build -u root --cd /root/odroid-hc-encrypted-omv --exec git pull
    wsl -d hc-build -u root --cd /root/odroid-hc-encrypted-omv --exec bash wsl2/setup.sh E:\hc-images /etc/hc-build-board.pub

To get the normal Windows access back, restore `/etc/wsl.conf.before-hc-build` and `/etc/fstab.before-hc-build`, then run `wsl --terminate hc-build`.

To remove everything, **which erases all files in this WSL2 system**, but not `E:\hc-images`:

    wsl --unregister hc-build

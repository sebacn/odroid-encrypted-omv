# odroid-hc4-encrypted-omv

Builds a Debian 13 image for the Odroid HC4 with an encrypted Btrfs root (LUKS2) that you unlock over SSH at boot. OpenMediaVault 8 is installed on top. It uses Armbian's official build system.

**Status:** built on WSL2, booted and unlocked over SSH on a real HC4. OpenMediaVault is not tested yet.

**Never commit an image, a private key or a passphrase.** An image contains the disk's encryption key.

## Build

You need Ubuntu 24.04 on a PC, in a full VM or in WSL2, with 8 GB RAM and about 50 GB free. In WSL, keep the files inside Linux (`~`), not under `/mnt/c`.

    sudo bash build-hc4-image.sh ~/.ssh/id_ed25519.pub 2>&1 | tee build.log

The image ends up in `/opt/armbian-build/output/images`. Settings you can change with environment variables: `WORK`, `ARMBIAN_BRANCH` (default `v26.11`) and `PORT` (default `2022`). Put them after `sudo`: `sudo PORT=2222 bash build-hc4-image.sh ...`

## First boot

1. Leave the data disks out. Write the image to a microSD card.
2. Hold the button on the bottom while powering on, to skip Petitboot.
3. Unlock with the temporary passphrase `change-me-now`:

       ssh -p 2022 root@HC4_IP

4. Connect on port 22 and finish Armbian's first login (`root` / `1234`).
5. Set your own long passphrase, before connecting any data disk:

       DEV=$(blkid -t TYPE=crypto_LUKS -o device)
       cryptsetup luksChangeKey --pbkdf pbkdf2 "$DEV"
       reboot

6. If `df -h /` still shows a small root: `btrfs filesystem resize max /`
7. Install OpenMediaVault: `armbian-config --cmd OMV001`
8. Once it works, delete every copy of the image.

To approve the unlock from your phone with Telegram or Viber, see [remote-unlock](remote-unlock/README.md).

**Nothing on the serial console after `Starting kernel ...`?** That is normal: kernel messages are off and the passphrase prompt goes to HDMI. Try SSH first. To see everything on serial, set `verbosity=7` in `/boot/armbianEnv.txt` and add `extraargs=ignore_loglevel earlycon console=ttyAML0,115200`.

`/boot` is not encrypted, because the board has to start from it.

## License

[MIT](LICENSE)

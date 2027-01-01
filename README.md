# odroid-hc-encrypted-omv

Builds a Debian 13 image for the Odroid HC4 with an encrypted Btrfs root (LUKS2) that you unlock over SSH at boot. OpenMediaVault 8 is installed on top. It uses Armbian's official build system.

**Status:** built on WSL2, booted and unlocked over SSH on a real HC4. OpenMediaVault 8.11 installs there, and the board restarts and unlocks afterwards, also after a kernel update (6.18.64 to 7.3.11). Data disks are not tested yet.

**Odroid HC2?** It has its own script and guide: [hc2/README.md](hc2/README.md). Everything below is for the HC4.

**Never commit an image, a private key or a passphrase.** An image contains the disk's encryption key.

## Build

You need Ubuntu 24.04 on a PC, in a full VM or in WSL2, with 8 GB RAM and about 50 GB free. In WSL, keep the files inside Linux (`~`), not under `/mnt/c`. To keep the build away from your Windows files, use a [restricted WSL2 system](wsl2/README.md).

    curl -fsSLO https://raw.githubusercontent.com/sebacn/odroid-hc-encrypted-omv/main/build-hc4-image.sh
    sudo bash build-hc4-image.sh ~/.ssh/id_ed25519.pub 2>&1 | tee build.log

The image ends up in `/opt/armbian-build/output/images`. Settings you can change with environment variables: `WORK`, `ARMBIAN_BRANCH` (default `v26.11`) and `PORT` (default `2022`). Put them after `sudo`: `sudo PORT=2222 bash build-hc4-image.sh ...`

**Faster OpenMediaVault install:** add `OMV=yes`. The image then also gets OpenMediaVault's packages and its installer:

    sudo OMV=yes bash build-hc4-image.sh ~/.ssh/id_ed25519.pub 2>&1 | tee build.log

OpenMediaVault itself is still installed on the HC4, because its setup needs the running board and creates a private SSH key, which must not be the same on every board. On a real HC4, the install from such an image took 9 minutes 25 seconds. A slow microSD card can take much longer: [test yours](hc2/README.md#build).

This image contains Debian, the encrypted root and SSH unlock. OpenMediaVault, phone approval and the data disks are installed later on the running HC4, so they never need a new image:

| Step | Where | How |
|---|---|---|
| 1. Build the image | PC | [Build](#build) |
| 2. Start it and set your own passphrase | HC4 | [First boot](#first-boot) |
| 3. Install OpenMediaVault | HC4 | [First boot](#first-boot), step 7 |
| 4. Phone approval: server part (optional) | Ubuntu server | [Phone approval](#phone-approval-optional) |
| 5. Phone approval: HC4 part (optional) | HC4 | [Phone approval](#phone-approval-optional) |
| 6. Encrypted data disks (optional) | HC4 | [Data disks](#data-disks-optional) |

Check that each step works before the next one.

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
7. Install OpenMediaVault, as root.

   If you built the image with `OMV=yes`, run `install-omv8.sh`. **Don't switch the HC4 off before it says that OpenMediaVault is installed.** To be faster, it saves everything to the card only at the end. After a power cut, write the image again. Until the next restart, `systemctl --failed` may list `salt-minion`, which OpenMediaVault turns off, and `smartmontools`, if no data disk is connected.

   With any other image, use Armbian's installer. The first command corrects an address in Armbian's installer: the old one now redirects to unencrypted http, which apt refuses (`Redirection from https to 'http://...' is forbidden`):

       sed -i 's|packages.openmediavault.org/public|packages.openmediavault.org|' /usr/lib/armbian-config/config.software.sh
       armbian-config --cmd OMV001

   Reboot, open `http://HC4_IP`, log in as `admin` / `openmediavault` and change the password.
8. Once it works, delete every copy of the image.

**An update fails with `404 Not Found` for an Armbian package?** See the [fix in the HC2 guide](hc2/README.md#first-boot), which is the same for the HC4.

**Nothing on the serial console after `Starting kernel ...`?** That is normal: kernel messages are off and the passphrase prompt goes to HDMI. Try SSH first. To see everything on serial, [turn on the serial log](serial-log/README.md).

`/boot` is not encrypted, because the board has to start from it.

## Phone approval (optional)

Approve each start in Telegram or Viber. SSH unlock keeps working. The [full guide](remote-unlock/README.md) explains the bots, nginx, Cloudflare and all options.

```mermaid
sequenceDiagram
    autonumber
    participant H as HC4<br/>(key half A)
    participant S as Your server<br/>(key half B)
    participant M as Telegram / Viber
    actor Y as You

    Note over H: Power on, root disk is locked
    H->>S: May I unlock? (HTTPS through Cloudflare and nginx)
    S->>M: Question with two buttons
    M->>Y: "hc4 wants to unlock its disk"
    loop Every 3 seconds
        H->>S: Any answer yet?
    end

    alt You press Approve
        Y->>M: Approve
        M->>S: Approved
        S-->>H: Key half B, only once
        Note over H: A + B unlock the root disk
        H->>S: Unlocked, starting
        S->>Y: Message: system is starting
        Note over H: Keys on the root disk<br/>unlock the data disks, then<br/>OpenMediaVault starts its services
    else You press Deny
        Y->>M: Deny
        M->>S: Denied
        S-->>H: Denied
        Note over H: Waits for SSH,<br/>or powers off (optional)
    else No answer
        Note over H: Asks again, or powers off<br/>after 10 minutes (optional)
    end
    Note over H,Y: SSH on port 2022 can unlock the disk at any time while it waits
```

The HC4 only makes outgoing connections, so it works behind NAT and a firewall. Neither key half opens the disk alone.

To set it up:

1. On the Ubuntu server, with the Docker network of your nginx container:

       curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc-encrypted-omv/main/remote-unlock/server/install.sh | sudo bash -s -- your_nginx_network

2. Add the bot token, start the service and add it to nginx, as the script and the guide say.
3. On the HC4, as root:

       curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc-encrypted-omv/main/remote-unlock/hc4/install.sh | bash -s -- https://your.domain

4. On the server, in `/opt/hc4-unlock`, paste the line the HC4 printed:

       docker compose run --rm hc4-unlock add-device
       docker compose restart

5. Reboot the HC4 and approve the message.

## Data disks (optional)

OpenMediaVault's LUKS plugin encrypts the disks and unlocks them after the root disk. **Creating an encrypted device erases the disk.** Follow [these steps](remote-unlock/README.md#encrypted-data-disks), then make OpenMediaVault wait for the disks. On the HC4, as root:

    curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc-encrypted-omv/main/remote-unlock/hc4/data-disks.sh | bash -s -- install

## License

[MIT](LICENSE)

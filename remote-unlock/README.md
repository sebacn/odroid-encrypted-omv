# Unlock the HC4 from your phone

When the HC4 starts, you get a Telegram or Viber message with **Approve** and **Deny**. Approve, and the disk unlocks. SSH on port 2022 and the console keep working as before.

The HC4 only makes outgoing HTTPS connections, so it can stay behind NAT and a firewall.

The [diagram in the main README](../README.md#phone-approval-optional) shows each step.

## How the key is protected

- The disk gets an extra random key in its own LUKS slot (7). Your passphrase is not used or sent.
- Half of that key is on the HC4, the other half on the server. Neither half opens the disk alone. Telegram, Viber and Cloudflare never see the HC4's half.
- The server hands out its half once, within 2 minutes of your approval. Only the user id in the configuration can approve.
- `/boot` is not encrypted. Someone with the SD card can send a real-looking request, so **approve only when you expect a start**. If the HC4 is stolen: deny, then revoke it on the server.

The scripts run straight from GitHub as root. To read one first, open its address in a browser.

## 1. Server (Ubuntu, nginx in Docker)

1. Find the Docker network of your nginx container:

       docker network ls

2. Install the service in `/opt/hc4-unlock`, with that network name at the end:

       curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/main/remote-unlock/server/install.sh | sudo bash -s -- your_nginx_network

3. Choose the apps and add the bot token (see below), then start it:

       sudo nano /opt/hc4-unlock/data/config.ini
       cd /opt/hc4-unlock && sudo docker compose up -d --build

4. Put the contents of `/opt/hc4-unlock/nginx-location.conf` into the `server { }` block of your HTTPS site and reload nginx.
5. In Cloudflare, add a rule that skips bot checks and challenges for paths starting with `/hc4-unlock/`. The HC4 and Viber cannot solve them.
6. Check: `https://your.domain/hc4-unlock/time` must show a number.

Run all `docker compose` commands below in `/opt/hc4-unlock`, with `sudo` if needed.

**Telegram:** create a bot with @BotFather and put its token in `telegram_token`. After the start, send `/id` to the bot, put the number in `telegram_user`, then `docker compose restart`. Use a bot that nothing else uses.

**Viber:** put the token in `viber_token` and restart, then:

    docker compose run --rm hc4-unlock viber-webhook https://your.domain

This **replaces the bot's current webhook**, so another program using the same bot stops getting messages. Send `id` to the bot, put the answer in `viber_user` and restart.

Check the messages: `docker compose run --rm hc4-unlock test-message`

## 2. HC4

First set your own disk passphrase and test it with a reboot.

1. On the HC4, as root:

       curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/main/remote-unlock/hc4/install.sh | bash -s -- https://your.domain

   It asks for your disk passphrase and prints one secret line.

2. On the server, run this and paste the line:

       docker compose run --rm hc4-unlock add-device
       docker compose restart

3. Reboot the HC4 and approve the message.

## Messages from the HC4

Besides the question, you get a message when:

- the disk is unlocked and the system starts, after your approval or over SSH or the console
- you approved, but unlocking failed
- the HC4 is about to power off, because of Deny or no answer

The start message means that the root file system is mounted. It does not say whether all services started. If the server does not answer, the HC4 tries for at most about 25 seconds and then starts normally.

## Encrypted data disks

One approval opens everything: the keys of the data disks are on the encrypted root disk, so they can only be used after it is unlocked. A stolen data disk stays locked. Do these steps after your own passphrase for the root disk is set and OpenMediaVault runs.

1. Install the plugin `openmediavault-luksencryption` (from omv-extras).
2. In **Storage > Encryption**, create an encrypted device on each data disk. **This erases the disk. Copy your data somewhere else first.** Choose a strong passphrase. Both disks can have the same one. Keep it somewhere safe, because you need it if the SD card fails.
3. Unlock both devices, then create and mount the file systems in **Storage > File Systems**.
4. Turn on auto-unlock for each device, with the **key file** method.
5. Download a header backup of each device and keep it off the HC4. A damaged header makes the data unreadable.
6. As root on the HC4, make OpenMediaVault wait for the disks:

       curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/main/remote-unlock/hc4/data-disks.sh | bash -s -- install

7. Reboot, approve, and check with `hc4-data-disks status`.

At each start Samba, NFS, rsync, Docker and the OpenMediaVault engine wait up to 2 minutes until the disks are unlocked and mounted. You get a message either way. If a disk is missing, file sharing and Docker stay off, so nothing is written to the SD card by mistake. The web interface and SSH still work. Then:

- `hc4-data-disks retry` after you fixed the problem
- `hc4-data-disks start-anyway` to start with the disks that work, until the next reboot

`hc4-data-disks remove` undoes the waiting. It does not change the disks.

## Power off on Deny

By default, Deny only stops the request, and the HC4 keeps waiting for SSH or the console. To power it off instead, set this in `data/config.ini` on the server and run `docker compose restart`:

    deny_poweroff = yes

The button then says **Deny and power off**. To start the HC4 again you need physical access: press its power button or reconnect the power. If the disk was already unlocked another way, the HC4 stays on.

With this option on, the HC4 also powers off when nobody answers within 10 minutes. Change the time in minutes, or use `0` to keep it waiting:

    poweroff_timeout = 10

The time starts when the message has been sent, so a failed internet connection or server alone does not power it off. SSH unlock must also be finished within this time. **After a power cut the HC4 starts, asks, and stays off if you miss the message.**

## Cloudflare Access (optional)

Access stops strangers at Cloudflare, before they reach the server. Set it up only when phone approval already works. It does not help if the HC4 or its SD card is stolen, because the Access token is on the same unencrypted `/boot`.

First make sure that nobody can go around Cloudflare to your server's own address: use Cloudflare Tunnel, Authenticated Origin Pulls, or a firewall that allows only Cloudflare.

Keep this order, so the HC4 is never locked out:

1. In Cloudflare: **Zero Trust > Access controls > Service credentials > Service Tokens**, create a token. Copy the Client ID and the Client Secret. The secret is shown only once.
2. On the HC4, as root, enter both values:

       curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/main/remote-unlock/hc4/install.sh | bash -s -- access

3. In Cloudflare, create a self-hosted Access application with exactly these two paths and a policy with the action **Service Auth** that includes your token:

   - `your.domain/hc4-unlock/request`
   - `your.domain/hc4-unlock/event`

   Leave out `/hc4-unlock/viber`, because Viber cannot send the token and its messages are checked by signature. Leave out `/hc4-unlock/time` too: the HC4 needs it to set its clock, before it can log in safely.
4. On the HC4, check that the login still works. This sends no message:

       curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/main/remote-unlock/hc4/install.sh | bash -s -- check

5. On any other computer, check that strangers are blocked. This must print the Cloudflare page or an error from Cloudflare, not an empty answer:

       curl -i -X POST https://your.domain/hc4-unlock/request

**The token expires**, after one year by default. Then phone approval stops and only SSH or the console works. Refresh the token in Cloudflare before that: it keeps the same values, so the HC4 needs no change. For a new secret, run `access` again. To stop using Access, first delete the application in Cloudflare, then run `access off`.

## Updates

Package and kernel updates on the HC4 rebuild the initramfs, and the unlock client is added again automatically. The LUKS keys do not change.

These need action:

- **New image on the SD card:** install again and add the new line on the server.
- **New server address:** remove it (see below), then install with the new address.
- **Do not remove** `curl`, `dropbear-initramfs` or `cryptsetup-initramfs`.

After a kernel or Debian version update, check before you reboot (as root):

    for f in /boot/initrd.img-*; do echo "$f"; lsinitramfs "$f" | grep -E 'bin/(curl|hc4-unlock|dropbear|cryptroot-unlock)$|etc/hc4-unlock/config$'; done
    ls -l /boot/uInitrd

The newest kernel must list all five files, and `uInitrd` must point to the same version. If not, run `update-initramfs -u -k all` and check again.

SSH unlock uses the same initramfs. Before a Debian version upgrade, make a backup and have a serial or HDMI console ready.

To get a new version of these scripts, update the server first, then the HC4. Settings and keys are kept:

    # server
    curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/main/remote-unlock/server/install.sh | sudo bash

    # HC4, as root
    curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/main/remote-unlock/hc4/install.sh | bash -s -- update
    curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/main/remote-unlock/hc4/data-disks.sh | bash -s -- install    # only if you use it

## Remove or revoke

- HC4: `curl -fsSL https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/main/remote-unlock/hc4/install.sh | bash -s -- remove`
- Server: `docker compose run --rm hc4-unlock remove-device hc4`, then `docker compose restart`

## If no message arrives

Unlock over SSH, then look at `dmesg | grep hc4-unlock` on the HC4 and `docker compose logs` on the server.

## Clock

The time zone you chose is on the encrypted disk and is used after unlocking. HTTPS needs only the right time, not the zone. If the board's clock is wrong before unlocking, the client takes the time from your server.

## Tests

    python3 remote-unlock/tests/test_remote_unlock.py

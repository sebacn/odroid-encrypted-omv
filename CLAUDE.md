# Project

Builds an Armbian (Debian 13) image for the Odroid HC4 with a LUKS2-encrypted Btrfs root, SSH unlock at boot, and OpenMediaVault 8 installed after first boot. See README.md for the steps.

## Files

- `build-hc4-image.sh`: checks the host, then runs Armbian's `compile.sh`. The Armbian checkout is in `/opt/armbian-build`. With `OMV=yes` the image also gets OpenMediaVault's packages and `hc4/install-omv8.sh`.
- `build-hc2-image.sh`, `hc2/`: the 32-bit Odroid HC2, kept separate so that changes there cannot affect the HC4. `hc2/install-omv8.sh` builds the two packages OpenMediaVault 8 lacks for 32-bit. When OpenMediaVault raises its Salt version, update the versions at the top of that script. With `OMV=yes` the PC builds them in a temporary armhf Debian (kept in `userpatches/hc2-omv`), and the image must stay free of compilers.
- `serial-log/`: guide to turn the serial boot log on and off on all boards, through `/boot/armbianEnv.txt`.
- `wsl2/`: a WSL2 system that sees one Windows folder. `setup.sh` applies the limits and adds the user `builder`, who may only run `sudo hc-build hc4|hc2`. Never connect to WSL2's internal Hyper-V sockets to test it: that stopped all WSL2 systems until `wsl --shutdown`.
- `remote-unlock/`: unlock approval by Telegram or Viber. `server/` runs in Docker, `hc4/` on the board. Data disks: OpenMediaVault's LUKS plugin unlocks them, `data-disks.sh` makes the services wait. Run its tests after changes.

## Building

- The build needs root and can take hours. Don't start it yourself. Ask the user to run the README command in a second terminal, then read `build.log`.
- Armbian's detailed logs are in `/opt/armbian-build/output/logs`.
- Host: Ubuntu 24.04, possibly WSL2. Not Docker, because LUKS needs the device mapper. Keep `PREFER_DOCKER=no`.
- Work inside the Linux file system, never under `/mnt/c`.

## Known so far

- The image builds in WSL2 (about 35 minutes with 24 cores), boots on a real HC4 and unlocks over SSH.
- `ERROR: Failed to update binfmts` for other architectures is harmless if `arch-test arm64` says `ok`.
- Armbian writes the passphrase to its log, so the script uses a temporary one that is changed on the board.
- HC4: `armbian-config --cmd OMV001` (26.8.0) fails with "Failed to update repositories after adding OMV", because it uses `packages.openmediavault.org/public`, which redirects to http. README step 7 corrects the address. With that, OpenMediaVault 8.11.0 installed on a real HC4. Remove the workaround once Armbian fixes `module_omv.sh`.
- HC2: the image boots and unlocks on a real board marked `XU4S`, and `hc2/install-omv8.sh` installed OpenMediaVault 8.11.0 there. `uInitrd` was 19 MB afterwards (limit 32 MB). The first install of OpenMediaVault runs under `eatmydata`, because a slow card made it take over two hours. Updates on an installed system must not.
- HC2: `/etc/snapper/configs/root` was empty after the first start, probably from a power cut. `armbian-snapshots` 1.0.9 only checks that the file exists. The repair is in `hc2/README.md`.

## Rules

- Never commit or print images, private keys or real passphrases.
- Never run `dd`, `mkfs`, `wipefs`, `cryptsetup` or partitioning tools on a real disk. Give the user the command and say what it erases.
- Run `shellcheck *.sh hc2/*.sh hc4/*.sh` after every script change.
- Fix problems in this repo, not by editing `/opt/armbian-build`. Use `userpatches/` or build options.
- Work on a branch and open a pull request.

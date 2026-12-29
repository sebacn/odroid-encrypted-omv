# Project

Builds an Armbian (Debian 13) image for the Odroid HC4 with a LUKS2-encrypted Btrfs root, SSH unlock at boot, and OpenMediaVault 8 installed after first boot. See README.md for the steps.

## Files

- `build-hc4-image.sh`: checks the host, then runs Armbian's `compile.sh`. The Armbian checkout is in `/opt/armbian-build`.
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

## Rules

- Never commit or print images, private keys or real passphrases.
- Never run `dd`, `mkfs`, `wipefs`, `cryptsetup` or partitioning tools on a real disk. Give the user the command and say what it erases.
- Run `shellcheck *.sh` after every script change.
- Fix problems in this repo, not by editing `/opt/armbian-build`. Use `userpatches/` or build options.
- Work on a branch and open a pull request.

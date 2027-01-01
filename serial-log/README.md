# Serial boot log: HC1, HC2 and HC4

By default the serial console goes quiet after `Starting kernel ...`. That is normal: kernel messages are off, and the passphrase prompt goes to the HDMI output, which the HC1 and HC2 don't have. This guide sends everything to serial, and turns it off again.

**Try without serial first.** If the board starts, its log is already there over SSH: `journalctl -b`. Serial is for a board that doesn't get that far.

**Status:** an HC2 image with these settings showed the kernel messages and the passphrase prompt on a real board, and started normally after they were removed. On the HC4, only the change to the file was tested, on a copy of the image.

## Connect the adapter

**The boards use different voltages. An adapter for the HC4 can damage an HC1 or HC2.**

| | HC4 | HC1 / HC2 |
|---|---|---|
| Signal voltage | 3.3 V | **1.8 V** |
| Pin 1 | VCC | VCC |
| Pin 2 | TXD, from the board | TXD, from the board |
| Pin 3 | RXD, to the board | RXD, to the board |
| Pin 4 | GND | GND |
| Linux name | `ttyAML0` | `ttySAC2` |

The pins are from Hardkernel's wiki for the [HC4](https://wiki.odroid.com/odroid-hc4/hardware/hardware) and the [XU4](https://wiki.odroid.com/odroid-xu4/hardware/hardware). The HC1 and HC2 are based on the XU4, but we found no pinout of their own. So measure before you connect: with the power off, GND has contact with the metal of the network port. With the power on, VCC shows the voltage in the table.

1. Switch the board off and disconnect the data disks.
2. To record a log, connect only two wires: GND to GND, and the board's TXD to the adapter's RXD. To type as well, connect the board's RXD to the adapter's TXD.
3. Leave VCC open, unless your adapter needs it as a voltage reference, like Hardkernel's [USB-UART kit](https://wiki.odroid.com/accessory/development/usb_uart_kit). Never power anything from it.
4. Open the port with 115200 baud, 8N1, no flow control, and save the output to a file. In PuTTY: connection type Serial, then Session > Logging > All session output.
5. Start recording, then switch the board on.

## Turn it on

On the running board, as root:

    F=/boot/armbianEnv.txt
    touch "$F"
    sed -i -e '/^verbosity=/d' -e '/^console=/d' -e '$a\' "$F"
    printf 'verbosity=7\nconsole=serial\n' >> "$F"
    cat "$F"
    reboot

Keep all other lines. On the HC4, the line with `cryptdevice=` is needed to find the encrypted disk. On the HC1 and HC2 the file is missing in a new image. After the first start it can have a `usbstoragequirks=` line.

The passphrase prompt is now on serial too. SSH unlock on port 2022 works as before. On the HC4, HDMI stays without messages.

## Turn it off

    F=/boot/armbianEnv.txt
    touch "$F"
    sed -i -e '/^verbosity=/d' -e '/^console=/d' -e '$a\' "$F"
    printf 'verbosity=1\nconsole=both\n' >> "$F"
    cat "$F"
    reboot

These are the image's normal settings.

## If the board doesn't start

Change the file from a Linux PC, as root. `/boot` is the first partition and is not encrypted. Windows cannot open it.

**On the microSD card:** find the card with `lsblk`, and replace `sdX1` with its first partition:

    mkdir -p /mnt/hc-boot
    mount /dev/sdX1 /mnt/hc-boot

**Or in a copy of the image**, before you write it to a card. Use the image's real name:

    cp IMAGE.img serial-log.img
    mkdir -p /mnt/hc-boot
    mount -o loop,offset=4194304 serial-log.img /mnt/hc-boot

Then use the commands above with `F=/mnt/hc-boot/armbianEnv.txt` and without `reboot`. When done:

    umount /mnt/hc-boot

The copy contains the disk's encryption key, like the image. Delete it when you no longer need it.

## Still nothing after `Starting kernel ...`?

The kernel may stop before its serial port works. Add early messages. If the file already has an `extraargs=` line, add the words to that line instead.

HC4:

    echo 'extraargs=ignore_loglevel earlycon' >> "$F"

HC1 and HC2:

    echo 'extraargs=ignore_loglevel earlycon=exynos4210,0x12c20000' >> "$F"

Remove them again when you turn the log off. This deletes the whole line, so keep words of your own:

    sed -i '/^extraargs=/d' "$F"

## What the log tells you

| Last lines | Meaning |
|---|---|
| Nothing at all | Wiring, adapter, power or card |
| `Starting kernel ...` | Log is off, or the kernel stops very early |
| `Kernel panic` | The lines above it show the cause |
| `Please unlock disk armbian-root` | The start worked. Unlock it over SSH |
| `IP-Config: ... complete` and `address:` | The board's IP address, for `ssh -p 2022` |

Lines such as `File not found` before `Starting kernel ...` are normal on the HC1 and HC2: the boot script tries several places. The log shows IP and hardware addresses and the disk's ID, so read it before you publish it.

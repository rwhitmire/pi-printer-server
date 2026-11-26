# Pi Printer Server

Turn a Raspberry Pi into a wireless print server for an old USB-only Brother laser
printer, so Macs, iPhones, iPads, Android, Windows, ChromeOS and Linux can print to it
**without installing any drivers**.

```
Phones / laptops ──Wi‑Fi──▶ Raspberry Pi (CUPS + AirPrint / IPP Everywhere) ──USB──▶ Brother laser
```

Many older Brother lasers only speak a proprietary language and have no AirPrint, and
Brother's own Linux and macOS drivers are x86-only or no longer updated. The Pi runs
[CUPS](https://openprinting.github.io/cups/) with the open-source
[brlaser](https://github.com/Owl-Maintain/brlaser) driver and advertises the printer on
the network with Avahi. Devices send jobs in a standard format, and the Pi converts them
for the printer.

## Tested with

| | |
|---|---|
| Printer | Brother HL-L2300D (USB) |
| Pi | Raspberry Pi 2 Model B v1.1, USB Wi-Fi adapter (Realtek RTL8188CUS) |
| OS | Raspberry Pi OS Lite (32-bit) Trixie, 2026-10-06 release |
| Clients | Android, macOS (AirPrint), Fedora Linux |

Other Brother models that brlaser supports should work too; see [Other printers](#other-printers).

## What you need

- A Raspberry Pi. Any model works, but a Pi 2 or newer is recommended. A Pi 1 or Zero
  is slow at preparing pages.
- A network connection for the Pi: Ethernet, built-in Wi-Fi (Pi 3 and newer, Zero W), or
  a USB Wi-Fi adapter.
- A microSD card (8 GB or more). A name-brand A1/A2 card holds up best to power cuts.
- A USB printer cable.

## 1. Prepare the SD card

Choose the image that fits your Pi:

- **Raspberry Pi OS Lite (64-bit)** for a Pi 3, 4, 5 or Zero 2 W.
- **Raspberry Pi OS Lite (32-bit)** for a Pi 1, 2 or Zero.

You'll set the hostname `printer`, a username and password, SSH, and Wi-Fi if you're
using it. Use **either** option below.

### Option A: Raspberry Pi Imager

1. Install [Raspberry Pi Imager](https://www.raspberrypi.com/software/).
2. Choose your Pi model and the right Raspberry Pi OS Lite image.
3. In the customisation step, set:
   - the hostname `printer`
   - a username and password
   - your Wi-Fi details and Wi-Fi country
   - SSH turned on, with password login
4. Write the card.

### Option B: `prepare-image.py` (no Imager)

Use this if Imager doesn't work for you. On some Linux desktops it fails to open or
can't browse files when run as root.

```bash
# Download and verify the image (32-bit shown; use raspios_lite_arm64_latest for 64-bit)
curl -L --http1.1 -o raspios.img.xz https://downloads.raspberrypi.com/raspios_lite_armhf_latest
xz -dk raspios.img.xz

# Write your settings into the image. You're prompted for them; passwords aren't echoed.
./prepare-image.py raspios.img

# Write it to the card. Check the device name with lsblk first: this erases the card.
sudo dd if=raspios.img of=/dev/sdX bs=4M conv=fsync status=progress
```

The script sets up cloud-init, which configures Raspberry Pi OS on first boot (Trixie and
later). It stores only a password hash and a derived Wi-Fi key, never the plain-text
passwords. You can also run it on a card that has already been written,
`sudo ./prepare-image.py /dev/sdX`, and the Pi applies the new settings on its next boot.

It needs `mtools`, `mkpasswd` (from `whois` on Debian and Ubuntu) and `sfdisk`.

## 2. Boot the Pi

1. Put the card in the Pi.
2. Plug in the network (Ethernet or Wi-Fi adapter) and the printer, and turn the printer on.
3. Power up the Pi. The first boot takes 3 to 8 minutes depending on the model, and it
   may reboot once.
4. Connect from your computer:

```bash
ssh <username>@printer.local
```

If `printer.local` doesn't resolve, find the Pi's IP address in your router's device list.

## 3. Install the print server

```bash
scp install.sh <username>@printer.local:
ssh -t <username>@printer.local 'sudo ./install.sh --test'
```

`--test` prints a test page at the end. The script:

- Installs CUPS, the brlaser driver and Avahi.
- Finds the printer on USB, creates a shared print queue, and checks that the queue
  survives a CUPS restart.
- Keeps CUPS running all the time. Debian otherwise stops it after a minute idle, which
  takes the printer off the network.
- Turns on automatic security updates and disables `cups-browsed`, which isn't needed.
- Keeps logs in RAM to reduce SD card wear.

It's safe to re-run, for example to change options.

### Options

Set these as environment variables, e.g. `sudo PAPER=A4 DUPLEX=yes ./install.sh`:

| Variable       | Default            | Meaning                                    |
|----------------|--------------------|--------------------------------------------|
| `MODEL`        | `HL-L2300D`        | Printer model as `lpinfo` shows it         |
| `PAPER`        | `Letter`           | `Letter` or `A4`                           |
| `DUPLEX`       | `no`               | `yes` makes 2-sided printing the default   |
| `PRINTER_NAME` | `Brother_<MODEL>`  | Queue name in CUPS                         |
| `LOCATION`     | `Home`             | Location label shown to devices            |

## 4. Add the printer on each device

Devices must be on the same network as the Pi (not a guest network).

- **Mac:** System Settings → Printers & Scanners → Add Printer. Pick the Brother. "Use"
  should say **AirPrint**.
- **iPhone / iPad:** Share → Print. It appears automatically.
- **Android:** Settings → Connected devices → Printing → Default Print Service.
- **Windows 10/11:** Settings → Bluetooth & devices → Printers & scanners → Add device.
- **ChromeOS:** Settings → Advanced → Print and scan → Printers.
- **Linux:** most print dialogs find it automatically. Chrome on Linux only lists
  permanent queues, so add one:

  ```bash
  sudo lpadmin -p Brother_HL-L2300D -E -m everywhere \
    -v ipp://printer.local/printers/Brother_HL-L2300D -D "Brother HL-L2300D (Pi)"
  ```

## Managing the printer

- **Web admin:** `http://printer.local:631`. Log in with the Pi's username and password.
- **Queued jobs:** `lpstat -o`. **Cancel all:** `cancel -a`. **Status:** `lpstat -p`
- **Logs:** `journalctl -u cups -f`. Logs are kept in RAM, so they're cleared at reboot.
- **Updates:** security updates install automatically. Run
  `sudo apt update && sudo apt full-upgrade` now and then for everything else.

## Security and reliability

- **LAN only.** Printing and web admin only accept devices on the Pi's own network.
  Don't forward port 631 on your router.
- **Automatic security updates** via `unattended-upgrades`.
- **`cups-browsed` is disabled.** It isn't needed here, and it was the entry point for
  CVE-2024-47176.
- **Power cuts:** everything restarts on its own, and queued jobs are kept. The main risk
  is SD card corruption. Keep a backup image, or just reflash and re-run the scripts,
  which takes about 15 minutes.

## Troubleshooting

**The Pi boots (the green LED settles down) but never joins Wi-Fi.**
Raspberry Pi OS keeps Wi-Fi blocked until a Wi-Fi country is set. `prepare-image.py` sets
one; if you used another method, run this on the Pi (over Ethernet or with a keyboard):

```bash
for r in /sys/class/rfkill/rfkill*; do echo 0 | sudo tee $r/soft; done
sudo nmcli radio wifi on
```

Also check that your router broadcasts on 2.4 GHz if your adapter is 2.4 GHz-only.

**Devices don't see the printer.**
On the Pi, run `lpstat -p` and `ss -ltn | grep 631`. If there's no queue, or nothing is
listening on 631, re-run `install.sh` and look for the error it prints. Some routers
block discovery between devices ("AP/client isolation"); turn that off, or add the printer
by address: `ipp://printer.local/printers/Brother_HL-L2300D`.

**Raspberry Pi Imager's download fails with `nghttp2 ... PROTOCOL_ERROR`.**
Download the image with `curl --http1.1` (see Option B), then choose **Use custom** in
Imager, or use `prepare-image.py`.

**Jobs are stuck or the printer shows as stopped.**
Run `cupsenable Brother_HL-L2300D`. The queue retries automatically while the printer is
off.

**`lpadmin: Printer drivers are deprecated...`**
This warning is harmless. CUPS 2.x warns about all classic drivers. They keep working on
current Raspberry Pi OS.

## Other printers

Run `lpinfo -m | grep -i brlaser` on the Pi to see the models brlaser supports, then
pass the model name:

```bash
sudo MODEL=DCP-7065DN ./install.sh --test
```

Printers that brlaser doesn't support need a different driver. The rest of the setup is
the same, but `install.sh` would need changes to pick a non-brlaser driver.

## License

[MIT](LICENSE)

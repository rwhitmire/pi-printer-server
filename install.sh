#!/usr/bin/env bash
#
# Turn a Raspberry Pi into a wireless AirPrint / IPP Everywhere print server
# for a USB-connected Brother laser printer, using CUPS + the brlaser driver.
# Tested with the HL-L2300D; other brlaser-supported models should work by
# setting MODEL.
#
# Usage:
#   sudo ./install.sh [--test]
#
# Settings (override with environment variables, e.g. `sudo PAPER=A4 ./install.sh`):
#   MODEL         Model as lpinfo shows it      (default: HL-L2300D)
#   PRINTER_NAME  CUPS queue name               (default: Brother_<MODEL>)
#   PAPER         Letter or A4                  (default: Letter)
#   DUPLEX        yes = 2-sided by default      (default: no)
#   LOCATION      Shown to devices on the LAN   (default: Home)
#
# Safe to re-run: it updates the existing queue instead of duplicating it.

set -Eeuo pipefail

MODEL="${MODEL:-HL-L2300D}"
PRINTER_NAME="${PRINTER_NAME:-Brother_${MODEL}}"
PAPER="${PAPER:-Letter}"
DUPLEX="${DUPLEX:-no}"
LOCATION="${LOCATION:-Home}"
PRINT_TEST=no

for arg in "$@"; do
  case "$arg" in
    --test) PRINT_TEST=yes ;;
    -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

log()  { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

# Never exit silently: say which command failed.
trap 'printf "\033[1;31mError:\033[0m command failed on line %s: %s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR

# Restart CUPS and block until the scheduler is actually answering.
restart_cups() {
  systemctl restart cups
  for _ in {1..30}; do
    lpstat -r 2>/dev/null | grep -q "is running" && return 0
    sleep 1
  done
  journalctl -u cups -b --no-pager | tail -30 >&2
  die "CUPS didn't start (CUPS log above)."
}

[[ $EUID -eq 0 ]] || die "Run this with sudo: sudo $0"

case "$PAPER" in
  Letter|A4) ;;
  *) die "PAPER must be Letter or A4 (got '$PAPER')" ;;
esac

case "$DUPLEX" in
  yes) DUPLEX_OPT=DuplexNoTumble ;;
  no)  DUPLEX_OPT=None ;;
  *)   die "DUPLEX must be yes or no (got '$DUPLEX')" ;;
esac

log "Installing CUPS, the brlaser driver and Avahi (network discovery)"
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y cups cups-filters printer-driver-brlaser avahi-daemon unattended-upgrades

log "Starting services"
systemctl enable --now avahi-daemon cups

# cups-browsed discovers *other* network printers, which a print server doesn't
# need, and it has been an attack surface (CVE-2024-47176). Turn it off.
if systemctl list-unit-files cups-browsed.service >/dev/null 2>&1; then
  log "Disabling cups-browsed (not needed)"
  systemctl disable --now cups-browsed.service >/dev/null 2>&1 || true
  systemctl mask cups-browsed.service >/dev/null 2>&1
fi

log "Enabling automatic security updates"
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
systemctl enable --now unattended-upgrades.service

# Keep logs in RAM to cut SD card writes (and the risk of corruption on power
# loss). Logs are lost at reboot, which is fine for a print server.
log "Keeping system and CUPS logs in memory"
mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/volatile.conf <<'EOF'
[Journal]
Storage=volatile
RuntimeMaxUse=32M
EOF
systemctl restart systemd-journald

# Send CUPS's own log files to the (in-memory) journal instead of /var/log/cups.
set_cups_files_opt() {
  local key="$1" value="$2" conf=/etc/cups/cups-files.conf
  if grep -q "^${key} " "$conf"; then
    sed -i "s|^${key} .*|${key} ${value}|" "$conf"
  else
    echo "${key} ${value}" >> "$conf"
  fi
}
set_cups_files_opt ErrorLog syslog
set_cups_files_opt AccessLog syslog
set_cups_files_opt PageLog syslog

# Let the regular user manage printers from the web interface.
if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != root ]]; then
  usermod -aG lpadmin "$SUDO_USER"
fi

log "Enabling printer sharing and LAN web admin"
# Debian starts CUPS on demand and stops it after a minute idle, which takes the
# printer off the network. IdleExitTimeout=0 keeps it running.
cupsctl --share-printers --remote-admin IdleExitTimeout=0
# cupsctl makes CUPS restart itself; do a clean restart (which also applies the
# log settings above) and wait for it, so the steps below don't race it.
restart_cups

log "Looking for the printer on USB (make sure it is plugged in and switched on)"
URI=""
for _ in {1..30}; do
  URI="$(lpinfo --include-schemes usb -v 2>/dev/null \
          | awk -v m="$MODEL" '$2 ~ m {print $2; exit}' || true)"
  [[ -n "$URI" ]] && break
  sleep 2
done
[[ -n "$URI" ]] || die "No $MODEL found on USB. Check the cable and power, then re-run. ('lsusb' should list a Brother device.)"
echo "Found: $URI"

log "Finding the brlaser driver"
PPD="$(lpinfo -m 2>/dev/null \
        | awk -v m="$MODEL" '$1 ~ /brlaser/ && $0 ~ m {print $1; exit}' || true)"
[[ -n "$PPD" ]] || die "The installed brlaser package has no $MODEL driver. Run 'lpinfo -m | grep -i brlaser' to see what it supports."
echo "Using: $PPD"

log "Creating print queue '$PRINTER_NAME'"
lpadmin -p "$PRINTER_NAME" -E \
  -v "$URI" \
  -m "$PPD" \
  -D "Brother $MODEL" \
  -L "$LOCATION" \
  -o printer-is-shared=true \
  -o printer-error-policy=retry-job \
  -o PageSize="$PAPER" \
  -o Duplex="$DUPLEX_OPT"
lpadmin -d "$PRINTER_NAME"
cupsenable "$PRINTER_NAME"
cupsaccept "$PRINTER_NAME"

# Restart CUPS and make sure the queue was saved to disk and comes back.
log "Verifying the print queue survives a CUPS restart"
restart_cups
if ! lpstat -p "$PRINTER_NAME" >/dev/null 2>&1; then
  journalctl -u cups -b --no-pager | tail -30 >&2
  die "The print queue was lost after restarting CUPS (CUPS log above)."
fi
if ! ss -ltn | grep -q ':631 '; then
  journalctl -u cups -b --no-pager | tail -30 >&2
  die "CUPS isn't listening on the network (port 631). CUPS log above."
fi
echo "Queue OK and CUPS is listening on port 631."

# Raspberry Pi OS has no firewall by default, but open the ports if ufw is on.
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  log "Opening firewall ports for printing (631/tcp) and discovery (5353/udp)"
  ufw allow 631/tcp
  ufw allow 5353/udp
fi

if [[ "$PRINT_TEST" == yes ]]; then
  log "Sending a test page"
  lp -d "$PRINTER_NAME" /usr/share/cups/data/testprint
fi

HOST="$(hostname)"
IP="$(hostname -I | awk '{print $1}')"

log "Done!"
cat <<EOF

  Printer:     $PRINTER_NAME ($PAPER, duplex: $DUPLEX)
  Web admin:   http://$HOST.local:631   (or http://$IP:631)

  Devices on the same Wi-Fi should now find the printer automatically:
    - Mac / iPhone / iPad: shows up as an AirPrint printer
    - Android:             Default Print Service or Mopria
    - Windows 10/11:       Settings > Bluetooth & devices > Printers > Add device
    - ChromeOS:            Settings > Printers

  Print a test page any time with:
    lp -d $PRINTER_NAME /usr/share/cups/data/testprint

  Logs (kept in memory, cleared at reboot):
    journalctl -u cups -f
EOF

if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != root ]]; then
  echo
  echo "  ($SUDO_USER was added to the lpadmin group; log out and back in to use the web admin.)"
fi

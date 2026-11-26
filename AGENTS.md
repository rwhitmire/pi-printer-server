# AGENTS.md

Guidance for AI coding agents (and humans) working on this repo.

## What this is

Two scripts that turn a Raspberry Pi into a driverless (AirPrint / IPP Everywhere)
network print server for USB-only Brother lasers supported by
[brlaser](https://github.com/Owl-Maintain/brlaser):

- `prepare-image.py` runs on the user's computer. It writes cloud-init first-boot config
  (user, password hash, SSH, Wi-Fi, Wi-Fi country, timezone) into a Raspberry Pi OS
  image or an already-written SD card. It edits the FAT boot partition with **mtools**,
  without mounting, so it needs no root for image files.
- `install.sh` runs on the Pi as root. It installs CUPS, brlaser and Avahi, creates the
  shared queue, and hardens and tunes the system for unattended use.

The README is user-facing and written for non-experts. Keep it that way: steps they can
follow, and no jargon without a short explanation.

## Conventions

- `install.sh`: Bash with `set -Eeuo pipefail` and an `ERR` trap that reports the failing
  line. Use `log`/`warn`/`die`. It must stay **idempotent**, so re-running it updates
  config rather than duplicating it. Settings come from environment variables
  documented in the header comment, which is also the `--help` output.
- `prepare-image.py`: Python 3, standard library only, plus external `mtools`,
  `mkpasswd` and `sfdisk`. Secrets are prompted with `getpass` and never accepted as
  arguments. Store only a SHA-512 crypt hash and the PBKDF2-derived WPA PSK.
- Match the existing comment style: short comments that explain *why*, not *what*.

## Hard-won gotchas (don't regress these)

- **CUPS on-demand idle exit:** Debian runs `cupsd -l` and stops it after about 60 s
  idle, which closes port 631 and drops the mDNS ad. `install.sh` sets
  `IdleExitTimeout=0`.
- **`cupsctl` restarts CUPS asynchronously.** Anything that talks to CUPS right after can
  fail. Use `restart_cups`, which waits until `lpstat -r` reports "is running". Under
  `set -e` with `pipefail`, a failing `lpinfo` in `$(...)` aborts silently, so polling
  loops use `|| true`.
- **Verify the queue persists.** CUPS writes `printers.conf` lazily, and a crash right
  after `lpadmin` loses the queue. The script restarts CUPS and checks `lpstat -p` and
  port 631.
- **Wi-Fi is rfkill soft-blocked** on Raspberry Pi OS until a country is set, and
  **Raspberry Pi OS Lite doesn't ship the `rfkill` tool**. Unblock through
  `/sys/class/rfkill/*/soft` and `nmcli radio wifi on`. The country goes on the kernel
  cmdline (`cfg80211.ieee80211_regdom=`).
- **YAML booleans:** in cloud-init `runcmd` lists, a bare `on`, `off`, `yes` or `no`
  becomes a boolean. Quote them (`"on"`).
- **cloud-init only runs once per `instance_id`.** `prepare-image.py` writes a fresh
  `instance_id` to `meta-data` so re-running it on a booted card re-applies settings.
- **brlaser defaults to A4.** Always set `PageSize` explicitly.
- **Block devices aren't files:** use `os.path.exists`, not `isfile`, for `/dev/sdX`.

## Testing

There's no hardware in CI, so test what you can locally:

```bash
shellcheck install.sh tests/*.sh
python3 -m py_compile prepare-image.py
tests/test-prepare-image.sh    # runs prepare-image.py on a throwaway disk image
```

CI (`.github/workflows/ci.yml`) runs the same checks. When you change the prompts in
`prepare-image.py`, update the scripted answers in `tests/test-prepare-image.sh`, and
add assertions there for any new output.

Changes to `install.sh` behavior need a run on a real Pi before they're called done.
Say so plainly if you couldn't do that.

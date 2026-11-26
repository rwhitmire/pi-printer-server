#!/usr/bin/env python3
"""
Pre-configure a Raspberry Pi OS (Trixie or later) image for headless first boot,
without Raspberry Pi Imager.

Writes cloud-init settings into the image's boot partition: hostname, timezone,
a user with a password, SSH with password login, and optional Wi-Fi. Prompts for
the password and Wi-Fi details in the terminal, so they never appear on screen or
in shell history. Only a password hash and a derived Wi-Fi key are stored.

Usage:
    ./prepare-image.py path/to/raspios.img
    sudo ./prepare-image.py /dev/sdX      # an SD card that's already been written

The image must be uncompressed (.img, not .img.xz). Needs mtools and mkpasswd.
Safe to re-run: the Pi applies the new settings on its next boot.
"""

import getpass
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time

HOSTNAME = "printer"
DEFAULT_COUNTRY = "US"
GROUPS = "users,adm,dialout,audio,netdev,video,plugdev,input,gpio,sudo"


def die(msg):
    sys.exit(f"Error: {msg}")


def ask(prompt, default):
    return input(f"{prompt} [{default}]: ").strip() or default


def default_username():
    # Match the local user so `ssh printer.local` works without a username.
    user = os.environ.get("SUDO_USER") or getpass.getuser()
    return "pi" if user == "root" else user


def host_timezone():
    try:
        return os.readlink("/etc/localtime").split("zoneinfo/", 1)[1]
    except (OSError, IndexError):
        return "UTC"


def boot_partition(img):
    """Return the mtools image spec ("file@@offset") for the FAT boot partition."""
    out = subprocess.run(["sfdisk", "--json", img], check=True,
                         capture_output=True, text=True).stdout
    table = json.loads(out)["partitiontable"]
    sector = table.get("sectorsize", 512)
    for part in table["partitions"]:
        if part["type"].lower() in ("c", "b", "e"):
            return f"{img}@@{part['start'] * sector}"
    die("no FAT boot partition found in image")


def yaml_str(s):
    # JSON strings are valid double-quoted YAML scalars.
    return json.dumps(s)


def ask_password():
    while True:
        pw = getpass.getpass("Password for the Pi user: ")
        if not pw:
            print("The password can't be empty.")
            continue
        if pw != getpass.getpass("Repeat password: "):
            print("Passwords don't match, try again.")
            continue
        return pw


def hash_password(pw):
    return subprocess.run(["mkpasswd", "--method=sha-512", "--stdin"], input=pw,
                          check=True, capture_output=True, text=True).stdout.strip()


def user_data(username, pw_hash, timezone):
    return f"""#cloud-config
hostname: {HOSTNAME}
manage_etc_hosts: true
timezone: {timezone}

users:
  - name: {username}
    groups: {GROUPS}
    shell: /bin/bash
    lock_passwd: false
    passwd: {yaml_str(pw_hash)}
    sudo: ALL=(ALL) NOPASSWD:ALL

ssh_pwauth: true

runcmd:
  # Raspberry Pi OS Lite has no rfkill tool, so unblock Wi-Fi through sysfs.
  - [sh, -c, "for r in /sys/class/rfkill/rfkill*; do echo 0 > $r/soft; done"]
  - [nmcli, radio, wifi, "on"]
  - [systemctl, enable, --now, ssh]
"""


def network_config(ssid, wifi_pw):
    cfg = """network:
  version: 2
  ethernets:
    eth0:
      dhcp4: true
      optional: true
"""
    if ssid:
        # Store the derived WPA key instead of the plain-text password.
        psk = hashlib.pbkdf2_hmac("sha1", wifi_pw.encode(), ssid.encode(), 4096, 32).hex()
        cfg += f"""  wifis:
    wlan0:
      dhcp4: true
      optional: true
      access-points:
        {yaml_str(ssid)}:
          password: {yaml_str(psk)}
"""
    return cfg


def read_file(part, name):
    return subprocess.run(["mtype", "-i", part, f"::{name}"], check=True,
                          capture_output=True, text=True).stdout


def set_wifi_country(part, country):
    # Raspberry Pi OS keeps Wi-Fi blocked until a regulatory country is set.
    args = [a for a in read_file(part, "cmdline.txt").split()
            if not a.startswith("cfg80211.ieee80211_regdom=")]
    args.append(f"cfg80211.ieee80211_regdom={country}")
    write_file(part, "cmdline.txt", " ".join(args) + "\n")


def new_instance_id(part):
    # cloud-init only runs first-boot setup for an instance id it hasn't seen,
    # so a fresh id makes it re-apply these settings on an already-booted card.
    meta = [l for l in read_file(part, "meta-data").splitlines()
            if not l.startswith("instance_id:")]
    meta.append(f"instance_id: rpios-{int(time.time())}")
    write_file(part, "meta-data", "\n".join(meta) + "\n")


def write_file(part, name, content):
    with tempfile.NamedTemporaryFile("w", delete=False) as f:
        f.write(content)
    try:
        subprocess.run(["mcopy", "-o", "-i", part, f.name, f"::{name}"], check=True)
    finally:
        os.unlink(f.name)


def main():
    if len(sys.argv) != 2:
        die(f"usage: {sys.argv[0]} path/to/raspios.img")
    img = sys.argv[1]
    if img.endswith(".xz"):
        die("decompress the image first: xz -dk " + img)
    if not os.path.exists(img):
        die(f"{img} not found")
    if not os.access(img, os.W_OK):
        die(f"can't write to {img}; run with sudo")

    part = boot_partition(img)

    username = ask("Username for the Pi", default_username())
    pw_hash = hash_password(ask_password())
    timezone = ask("Timezone", host_timezone())

    ssid = input("Wi-Fi network name (leave blank for Ethernet only): ").strip()
    wifi_pw = ""
    if ssid:
        while len(wifi_pw) < 8:
            wifi_pw = getpass.getpass(f"Wi-Fi password for {ssid}: ")
            if len(wifi_pw) < 8:
                print("WPA passwords are at least 8 characters.")
    country = ask("Wi-Fi country code", DEFAULT_COUNTRY).upper()

    write_file(part, "user-data", user_data(username, pw_hash, timezone))
    write_file(part, "network-config", network_config(ssid, wifi_pw))
    write_file(part, "ssh", "")
    set_wifi_country(part, country)
    new_instance_id(part)

    print(f"""
Image configured:
  Hostname:  {HOSTNAME}  (reach it as {HOSTNAME}.local)
  User:      {username}  (password login over SSH)
  Network:   Ethernet{f" + Wi-Fi '{ssid}' (country {country})" if ssid else " only"}
  Timezone:  {timezone}
""")


if __name__ == "__main__":
    main()

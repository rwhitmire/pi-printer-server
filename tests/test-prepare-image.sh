#!/usr/bin/env bash
#
# Run prepare-image.py against a small throwaway disk image and check its output.
# Needs: sfdisk, mkfs.fat (dosfstools), mtools, mkpasswd, python3 with PyYAML.

set -Eeuo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

IMG="$WORK/test.img"
PART="$IMG@@1M"

truncate -s 80M "$IMG"
echo 'start=2048, size=131072, type=c' | sfdisk -q "$IMG"
mkfs.fat --offset 2048 "$IMG" 65536 >/dev/null 2>&1
echo 'console=tty1 root=PARTUUID=x rootwait' > "$WORK/cmdline.txt"
echo 'instance_id: rpios-image' > "$WORK/meta-data"
mcopy -i "$PART" "$WORK/cmdline.txt" ::cmdline.txt
mcopy -i "$PART" "$WORK/meta-data" ::meta-data

# Run twice to check that re-running doesn't duplicate settings.
for _ in 1 2; do
  printf 'testuser\nsecret\nsecret\nEurope/London\nTest Net\nwifipass123\ngb\n' \
    | setsid python3 -I "$ROOT/prepare-image.py" "$IMG" >/dev/null 2>&1
  sleep 1
done

python3 -I - "$PART" <<'EOF'
import subprocess, sys, yaml

part = sys.argv[1]
def read(name):
    return subprocess.run(["mtype", "-i", part, f"::{name}"], check=True,
                          capture_output=True, text=True).stdout

ud = read("user-data")
assert ud.startswith("#cloud-config\n"), "user-data must start with #cloud-config"
ud = yaml.safe_load(ud)
assert ud["hostname"] == "printer"
assert ud["timezone"] == "Europe/London"
assert ud["ssh_pwauth"] is True
user = ud["users"][0]
assert user["name"] == "testuser"
assert user["passwd"].startswith("$6$"), "password must be stored as a SHA-512 hash"
for cmd in ud["runcmd"]:
    assert all(isinstance(a, str) for a in cmd), f"non-string runcmd arg: {cmd}"
assert ["nmcli", "radio", "wifi", "on"] in ud["runcmd"]

net = yaml.safe_load(read("network-config"))["network"]
ap = net["wifis"]["wlan0"]["access-points"]["Test Net"]
# PSK for "wifipass123" on SSID "Test Net", as wpa_passphrase computes it.
import hashlib
assert ap["password"] == hashlib.pbkdf2_hmac("sha1", b"wifipass123", b"Test Net", 4096, 32).hex()

cmdline = read("cmdline.txt")
assert cmdline.count("cfg80211.ieee80211_regdom=") == 1, cmdline
assert "cfg80211.ieee80211_regdom=GB" in cmdline

meta = read("meta-data")
assert meta.count("instance_id:") == 1
assert "instance_id: rpios-image" not in meta, "instance_id must change on each run"

subprocess.run(["mtype", "-i", part, "::ssh"], check=True, capture_output=True)
print("prepare-image.py: all checks passed")
EOF

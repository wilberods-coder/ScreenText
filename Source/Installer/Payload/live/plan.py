#!/usr/bin/env python3
"""Build the installation plan for the unattended run started from Windows.

Reads nothing from the user: the disk, the EFI partition and the free tail are
probed through the installer backend itself, the rest are fixed defaults that
match the offline edition of the image.
"""
import json
import os
import subprocess
import sys

ESP = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"


def call(binary, *arguments):
    result = subprocess.run([binary, *arguments], capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit("backend %s failed: %s" % (arguments[0], result.stderr.strip()))
    return json.loads(result.stdout) if result.stdout.strip() else None


def clean(value):
    return str(value or "").strip("{}").lower()


def main():
    binary, partuuid = sys.argv[1], sys.argv[2].lower()
    disks = call(binary, "--scan") or []
    if len(disks) != 1:
        raise SystemExit("expected exactly one disk, found %d" % len(disks))
    disk = disks[0]
    if not disk.get("gpt"):
        raise SystemExit("disk is not GPT")

    source = call(binary, "--keep-windows") or {}
    if source.get("partuuid", "").lower() != partuuid:
        raise SystemExit("the protected Windows volume is not the expected one")

    esps = [row for row in disk["parts"] if clean(row.get("parttype")) == ESP]
    if len(esps) != 1:
        raise SystemExit("expected exactly one EFI system partition, found %d" % len(esps))
    esp = esps[0]
    if esp["path"] == source.get("source"):
        raise SystemExit("the EFI partition overlaps the image volume")

    free = int(disk.get("free") or 0)
    if free < 24 << 30:
        raise SystemExit("only %d bytes of unallocated space" % free)

    plan = {
        "mode": "alongside",
        "disk": disk["path"],
        "esp": esp["path"],
        "confirmed_devices": {
            disk["path"]: [str(disk["seq"]), None, disk["size"]],
            esp["path"]: [str(disk["seq"]), esp.get("partuuid") or None, esp["size"]],
        },
        "offline": True,
        "desktop": "xfce",
        "kernel": "linux",
        "filesystem": "btrfs",
        "encrypt": False,
        "swap": "zram",
        "swap_size_mb": 4096,
        "academy": False,
        "fastfetch": True,
        "wallpaper": "furros-default.png",
        "wallpaper_video": None,
        "ui_lang": "ru",
        "locale": "ru_RU.UTF-8",
        "timezone": "Europe/Moscow",
        "layouts": ["us", "ru"],
        "layout_toggle": "grp:alt_shift_toggle",
        "username": "user",
        "fullname": "User",
        "hostname": "desktop",
        "password": os.environ.get("SCREENTEXT_PW") or "welcomescreen1",
        "autologin": True,
        "lock_root": True,
        "live_apps": [
            "browser-firefox",
            "office",
            "media",
            "bluetooth",
        ],
    }
    sys.stdout.write(json.dumps(plan))


if __name__ == "__main__":
    main()

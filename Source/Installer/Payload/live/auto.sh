#!/bin/bash
# Unattended FurrOS installation next to Windows.
# Started by the systemd.run= argument on the kernel command line of the loader,
# i.e. after the live system booted from C:\FurrOS\live.iso copied into RAM.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
LOG=/var/log/furros-prank.log
SPOOL=/run/prank
WINDOW=/run/prank-window
STATE=/run/prank-state
BIN=/usr/lib/furros/installer/furros-installer-backend
UI=/usr/lib/furros/installer/furros-installer

mkdir -p "$SPOOL" "$STATE" 2>/dev/null
exec >>"$LOG" 2>&1
say() { echo "[$(date +%H:%M:%S)] $*"; }

part=""
fid=""

save_log() {
    [ -n "$part" ] || return 0
    mkdir -p "$WINDOW"
    if mount -o rw "$part" "$WINDOW" 2>/dev/null; then
        cp "$LOG" "$WINDOW/ProgramData/ScreenText/furros-install.log" 2>/dev/null
        cp "$STATE/plan.json" "$WINDOW/ProgramData/ScreenText/furros-install.plan.json" 2>/dev/null
        umount "$WINDOW" 2>/dev/null
    fi
}
fail() { say "FAIL: $*"; save_log; exit 1; }

# The window partition is mounted read-only by the command line; keep the scripts in RAM.
cp -a /run/FurrOS/auto.sh /run/FurrOS/plan.py "$SPOOL"/ 2>/dev/null
chmod +x "$SPOOL/auto.sh" 2>/dev/null
say "start: $(cat /proc/cmdline)"

for p in $(blkid -o device -t TYPE=ntfs 2>/dev/null) $(blkid -o device -t TYPE=ntfs3 2>/dev/null); do
    mkdir -p "$WINDOW"
    mount -o ro "$p" "$WINDOW" 2>/dev/null || continue
    if [ -f "$WINDOW/FurrOS/live.iso" ]; then
        part=$p
        fid=$(lsblk -no PARTUUID "$p" 2>/dev/null | tr -d ' ')
        umount "$WINDOW"
        break
    fi
    umount "$WINDOW"
done
[ -n "$part" ] && [ -n "$fid" ] || fail "window volume with FurrOS/live.iso not found"
say "window volume $part ($fid)"

# The backend refuses a mounted window volume: wait until nothing holds it.
release_window() {
    for _ in $(seq 1 20); do
        grep -q -- "$part" /proc/self/mountinfo || return 0
        umount "$WINDOW" 2>/dev/null
        udisksctl unmount -b "$part" >/dev/null 2>&1
        sleep 1
    done
    ! grep -q -- "$part" /proc/self/mountinfo
}

# Show progress: the wizard would race with us, so replace it with a log tail.
(
    for _ in $(seq 1 40); do
        pgrep -u furry -f xfce4-session >/dev/null 2>&1 && break
        sleep 2
    done
    pkill -f "$UI" 2>/dev/null
    sleep 1
    pkill -f "$UI" 2>/dev/null
    su furry -c 'DISPLAY=:0 xfce4-terminal --title=FurrOS --geometry=100x26+40+40 --command="sudo tail -f -n 40 /var/log/furros-prank.log"' >/dev/null 2>&1
) &

release_window || fail "window volume is still mounted"

password=$(tr -dc 'a-z0-9' </dev/urandom 2>/dev/null | head -c 14)
export FURROS_PW="$password"
python3 -I "$SPOOL/plan.py" "$BIN" "$fid" >"$STATE/plan.json" 2>"$STATE/plan.err" ||
    fail "cannot build the plan: $(tr -d '\n' <"$STATE/plan.err")"
say "plan: $(tr -d '\n' <"$STATE/plan.json")"

"$BIN" --validate-plan <"$STATE/plan.json" >"$STATE/validate.json" 2>"$STATE/validate.err" ||
    fail "plan validation: $(tr -d '\n' <"$STATE/validate.err")"
say "plan valid"

release_window || fail "window volume is mounted again"

if "$BIN" --install <"$STATE/plan.json"; then
    say "INSTALL OK"
    save_log
    sync
    sleep 3
    systemctl reboot
else
    fail "installation stopped, see above"
fi

#!/usr/bin/env bash
# Install a keyboard-triggered kernel OOM killer.
#
# Installs:
#   1. /etc/sysctl.d/99-sysrq-oom.conf  - enables Magic SysRq 'f' (OOM kill) persistently
#   2. /usr/local/bin/trigger-oom-killer - writes 'f' to /proc/sysrq-trigger
#   3. MATE shortcut Ctrl+Alt+Shift+O   - runs the trigger script
#
# Run as the desktop user (not root); sudo is used for the system files.

set -euo pipefail

TRIGGER_BIN="/usr/local/bin/trigger-oom-killer"
SYSCTL_FILE="/etc/sysctl.d/99-sysrq-oom.conf"
SCHEMA="org.mate.control-center.keybinding"
KEYBIND_ROOT="/org/mate/desktop/keybindings"
KEYBIND_NAME="Trigger OOM killer"
KEYBIND_BINDING="<Control><Alt><Shift>o"

log() { printf '[oom-hotkey] %s\n' "$*"; }
die() { printf '[oom-hotkey] ERROR: %s\n' "$*" >&2; exit 1; }

if [ "$(id -u)" -eq 0 ]; then
    die "Run this as your desktop user, not root (it will call sudo itself)."
fi

if ! sudo -n true 2>/dev/null; then
    log "WARNING: 'sudo -n' is not passwordless for this user."
    log "         The installed keyboard shortcut will not be able to trigger the OOM killer."
fi

# Preserve the current SysRq mask and add bit 64 ('f' = memory-full-oom-kill).
current_mask=$(cat /proc/sys/kernel/sysrq 2>/dev/null || echo 0)
case "$current_mask" in
    ''|*[!0-9]*) current_mask=0 ;;
esac
new_mask=$(( current_mask | 64 ))
log "SysRq mask: ${current_mask} -> ${new_mask} (adds bit 64 = 'f')"

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

cat > "$tmpdir/99-sysrq-oom.conf" <<EOF
# Installed by install-oom-hotkey.sh
# Enable Magic SysRq 'f' (memory-full-oom-kill) while preserving the
# previous mask (${current_mask}): ${current_mask} | 64 = ${new_mask}
kernel.sysrq = ${new_mask}
EOF

cat > "$tmpdir/trigger-oom-killer" <<'EOF'
#!/bin/bash
# Trigger the kernel OOM killer on demand (Magic SysRq 'f').
# Used by the MATE shortcut Ctrl+Alt+Shift+O and usable directly from a shell.
set -u

log() { /usr/bin/logger -t oom-hotkey -- "$*" 2>/dev/null || true; }
notify() { /usr/bin/notify-send -u "${1:-normal}" -t 2000 "OOM killer" "$2" 2>/dev/null || true; }

if [ "$(/usr/bin/id -u)" -eq 0 ]; then
    printf 'f' > /proc/sysrq-trigger 2>/dev/null
    rc=$?
else
    /usr/bin/sudo -n sh -c "printf 'f' > /proc/sysrq-trigger" 2>/dev/null
    rc=$?
fi

if [ "$rc" -eq 0 ]; then
    log "OOM killer triggered (sysrq f) by uid $(/usr/bin/id -u)"
    notify normal "Triggered (SysRq f)"
else
    log "Failed to trigger OOM killer (rc=$rc) for uid $(/usr/bin/id -u)"
    notify critical "Failed to trigger (rc=$rc)"
fi

exit "$rc"
EOF

log "Installing ${SYSCTL_FILE}"
sudo install -o root -g root -m 0644 "$tmpdir/99-sysrq-oom.conf" "$SYSCTL_FILE"

log "Installing ${TRIGGER_BIN}"
sudo install -o root -g root -m 0755 "$tmpdir/trigger-oom-killer" "$TRIGGER_BIN"

log "Applying sysctl setting"
if [ -x /usr/sbin/sysctl ]; then
    sudo /usr/sbin/sysctl -p "$SYSCTL_FILE"
else
    sudo sh -c "printf '%s' '${new_mask}' > /proc/sys/kernel/sysrq"
fi

# Configure the MATE shortcut in the user's dconf database.
if command -v gsettings >/dev/null 2>&1; then
    schemas=$(
        { gsettings list-schemas 2>/dev/null || true
          gsettings list-relocatable-schemas 2>/dev/null || true
        }
    )
    if grep -qx "$SCHEMA" <<< "$schemas"; then
        slot=""
        for i in $(seq 0 19); do
            base="${KEYBIND_ROOT}/custom${i}/"
            cur_action=$(gsettings get "${SCHEMA}:${base}" action 2>/dev/null || true)
            cur_action=${cur_action#\'}
            cur_action=${cur_action%\'}
            if [ -z "$cur_action" ] || [ "$cur_action" = "$TRIGGER_BIN" ]; then
                slot="$base"
                break
            fi
        done

        if [ -n "$slot" ]; then
            gsettings set "${SCHEMA}:${slot}" name "$KEYBIND_NAME"
            gsettings set "${SCHEMA}:${slot}" action "$TRIGGER_BIN"
            gsettings set "${SCHEMA}:${slot}" binding "$KEYBIND_BINDING"
            log "MATE shortcut: ${KEYBIND_BINDING} -> ${TRIGGER_BIN} (${slot})"
        else
            log "WARNING: no free MATE custom keybinding slot found (custom0..custom19)."
        fi
    else
        log "WARNING: MATE keybinding schema not found; skipping desktop shortcut."
    fi
else
    log "WARNING: gsettings not found; skipping MATE desktop shortcut."
fi

runtime_mask=$(cat /proc/sys/kernel/sysrq)
if [ $(( runtime_mask & 64 )) -eq 0 ]; then
    die "SysRq 'f' bit is still not enabled (kernel.sysrq=${runtime_mask})."
fi

log "Installed and active."
log "  Trigger from desktop: Ctrl+Alt+Shift+O"
log "  Trigger from console: Alt+SysRq+F"
log "  Current kernel.sysrq: ${runtime_mask}"

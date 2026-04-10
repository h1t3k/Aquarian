#!/bin/bash
# ═══════════════════════════════════════════════════════════════════════════
# Aquarian Idle Watcher
# ═══════════════════════════════════════════════════════════════════════════
# Monitors GNOME's screensaver lock signal via D-Bus.
# When the screen locks (idle timeout), switches to TTY1 (Aquarian)
# and optionally stops gdm3 to save resources.
#
# Runs as a systemd user service in the GNOME session.
# ═══════════════════════════════════════════════════════════════════════════

STOP_GDM_ON_LOCK="${STOP_GDM_ON_LOCK:-true}"

log() {
    logger -t aquarian-watcher "$1"
}

log "Aquarian idle watcher started (PID $$, STOP_GDM=$STOP_GDM_ON_LOCK)"

# Wait for a GNOME session to be available
sleep 3

# Monitor D-Bus for ScreenSaver ActiveChanged signal
dbus-monitor --session "interface='org.gnome.ScreenSaver',member='ActiveChanged'" 2>/dev/null | \
while read -r line; do
    # ActiveChanged emits: boolean true (locked) or boolean false (unlocked)
    if echo "$line" | grep -q "boolean true"; then
        log "Screen locked — switching to Aquarian on TTY1"

        # Switch to TTY1 where Aquarian is running
        sudo /usr/bin/chvt 1

        if [ "$STOP_GDM_ON_LOCK" = "true" ]; then
            # Small delay to let the VT switch complete
            sleep 1
            sudo /usr/bin/systemctl stop gdm3 2>/dev/null || sudo /usr/bin/systemctl stop gdm 2>/dev/null
            log "gdm3 stopped — Aquarian is now the lock screen"
        fi
    fi
done

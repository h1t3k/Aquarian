#!/bin/bash
# Aquarian Kiosk Locker
# Any keypress → password prompt → 3 attempts → back to Aquarian
# Correct password → starts gdm3 on TTY2+, switches to it dynamically
# No hardcoded usernames — detects the running user automatically.

KIOSK_USER="$(whoami)"
KIOSK_HOME="$(getent passwd "$KIOSK_USER" | cut -d: -f6)"

# Fail fast if we can't determine home — better than a black screen
if [ -z "$KIOSK_HOME" ] || [ ! -d "$KIOSK_HOME" ]; then
    echo "ERROR: Cannot determine home directory for $KIOSK_USER" >&2
    sleep 10
    exit 1
fi

export PERL5LIB="${KIOSK_HOME}/perl5/lib/perl5"
export TERM="${TERM:-linux}"
MAX_ATTEMPTS=3
PASSWORD_TIMEOUT=30
GDM_VT_POLL_ATTEMPTS=20
GDM_VT_POLL_INTERVAL=0.5
AQUA_PID=""
saved_stty=""

# ── Cleanup on exit/signal ──────────────────────────────────────────────────
cleanup() {
    [ -n "$AQUA_PID" ] && kill "$AQUA_PID" 2>/dev/null
    [ -n "$saved_stty" ] && stty "$saved_stty" 2>/dev/null
    reset
    exit 0
}
trap cleanup SIGINT SIGTERM SIGHUP

clear_password() {
    password=""
    unset password
}

find_gdm_vt() {
    loginctl list-sessions --no-legend 2>/dev/null \
        | awk '/[Gg]dm/ { for(i=1;i<=NF;i++) if($i ~ /^tty[0-9]+$/) { sub(/tty/,"",$i); print $i; exit } }'
}

wait_for_gdm_vt() {
    local attempt=0
    local gdm_vt=""

    while [ "$attempt" -lt "$GDM_VT_POLL_ATTEMPTS" ]; do
        gdm_vt="$(find_gdm_vt)"
        if [ -n "$gdm_vt" ]; then
            printf '%s\n' "$gdm_vt"
            return 0
        fi
        sleep "$GDM_VT_POLL_INTERVAL"
        attempt=$((attempt + 1))
    done

    return 1
}

start_display_manager() {
    if sudo systemctl start gdm3 2>/dev/null; then
        printf 'gdm3\n'
        return 0
    fi

    if sudo systemctl start gdm 2>/dev/null; then
        printf 'gdm\n'
        return 0
    fi

    return 1
}

# ── Preflight checks ────────────────────────────────────────────────────────
if [ "$EUID" -eq 0 ]; then
    echo "WARNING: Running as root is not recommended." >&2
fi

for cmd in asciiquarium stty dd reset tput logger clear su sudo systemctl loginctl awk; do
    if ! command -v "$cmd" &>/dev/null; then
        echo "ERROR: '$cmd' not found. Run setup-kiosk.sh first." >&2
        exit 1
    fi
done

# ── Main loop ───────────────────────────────────────────────────────────────
while true; do
    clear

    # Save terminal state before asciiquarium touches it
    saved_stty=$(stty -g 2>/dev/null)

    # Run asciiquarium with stdin from /dev/null so it can't consume keypresses
    asciiquarium </dev/null &
    AQUA_PID=$!

    # Give asciiquarium a moment to draw before we start listening
    sleep 0.5

    # Raw mode — catch a single keypress
    stty raw -echo 2>/dev/null
    dd bs=1 count=1 >/dev/null 2>&1
    stty "$saved_stty" 2>/dev/null

    # Kill asciiquarium and wait for it to fully exit
    kill "$AQUA_PID" 2>/dev/null
    wait "$AQUA_PID" 2>/dev/null
    AQUA_PID=""

    # Reset terminal to a clean state
    reset
    clear

    # ── Password loop ────────────────────────────────────────────────────────
    attempts=0
    unlocked=false

    while [ $attempts -lt $MAX_ATTEMPTS ]; do
        attempts=$((attempts + 1))
        echo ""
        echo "  $(tput bold)╔══════════════════════════════╗$(tput sgr0)"
        echo "  $(tput bold)║   Terminal locked.           ║$(tput sgr0)"
        echo "  $(tput bold)║   Enter password to unlock.  ║$(tput sgr0)"
        echo "  $(tput bold)╚══════════════════════════════╝$(tput sgr0)"
        echo ""
        printf "  Attempt %d of %d — Password: " "$attempts" "$MAX_ATTEMPTS"

        # Timeout after $PASSWORD_TIMEOUT seconds; return to aquarium if idle
        if ! read -rs -t "$PASSWORD_TIMEOUT" password; then
            echo ""
            echo "  Timed out (attempt $attempts/$MAX_ATTEMPTS)."
            logger -t kiosk-locker "Password timeout for $KIOSK_USER (attempt $attempts/$MAX_ATTEMPTS)"
            clear_password
            sleep 2
            clear
            continue
        fi
        echo ""

        # Reject empty passwords immediately
        if [ -z "$password" ]; then
            echo "  Password cannot be empty."
            logger -t kiosk-locker "Empty password attempt for $KIOSK_USER ($attempts/$MAX_ATTEMPTS)"
            clear_password
            sleep 1
            clear
            continue
        fi

        # Authenticate via PAM
        if echo "$password" | su -c "true" "$KIOSK_USER" 2>/dev/null; then
            clear_password
            unlocked=true
            break
        else
            clear_password
            logger -t kiosk-locker "Failed login attempt for $KIOSK_USER ($attempts/$MAX_ATTEMPTS)"
            echo "  Incorrect password."
            sleep 1
            clear
        fi
    done

    if $unlocked; then
        logger -t kiosk-locker "Successful unlock for $KIOSK_USER"
        clear
        echo ""
        echo "  Access granted. Welcome back."
        echo ""
        # Start gdm and wait for logind to report the VT it actually claimed.
        GDM_SERVICE="$(start_display_manager)"
        if [ -z "$GDM_SERVICE" ]; then
            logger -t kiosk-locker "Unlock failed for $KIOSK_USER: could not start gdm3 or gdm"
            echo "  Graphical login did not start. Returning to Aquarian..."
            sleep 3
            continue
        fi

        GDM_VT="$(wait_for_gdm_vt)"
        if [ -n "$GDM_VT" ]; then
            logger -t kiosk-locker "Switching $KIOSK_USER to gdm on tty${GDM_VT}"
            sudo chvt "$GDM_VT"
        else
            logger -t kiosk-locker "Unlock failed for $KIOSK_USER: ${GDM_SERVICE} did not claim a VT in time"
            sudo systemctl stop "$GDM_SERVICE" 2>/dev/null || true
            echo "  Graphical login did not claim a VT. Returning to Aquarian..."
            sleep 3
        fi
    else
        logger -t kiosk-locker "Lockout triggered for $KIOSK_USER after $attempts attempt(s) — returning to Aquarian"
        echo ""
        echo "  Access denied. Returning to Aquarian..."
        sleep 3
    fi
done
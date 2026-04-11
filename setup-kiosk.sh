#!/bin/bash
#
# Aquarian Kiosk Installer
#
# Run with sudo: sudo bash setup-kiosk.sh
#
#     BEFORE RUNNING: Set up SSH access first!
#     See README.md -> "Before You Install" section.
#     If this script fails mid-install, SSH is your recovery path.
#
# Automatically detects the invoking user - no hardcoded usernames.
# Will abort cleanly if any dependency can't be satisfied.
#
set -e

# -- Detect the real user (not root) --
KIOSK_USER="${SUDO_USER:-$(logname 2>/dev/null || whoami)}"
KIOSK_HOME="$(getent passwd "$KIOSK_USER" | cut -d: -f6)"
KIOSK_SCRIPT="/usr/local/bin/kiosk-aquarium"
PROFILE="${KIOSK_HOME}/.bash_profile"
GETTY_DIR="/etc/systemd/system/getty@tty1.service.d"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# -- Color helpers --
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BOLD='\033[1m'; NC='\033[0m'
ok()   { echo -e "  ${GREEN}${NC} $1"; }
warn() { echo -e "  ${YELLOW}${NC} $1"; }
fail() { echo -e "  ${RED}✗${NC} $1"; }

#
# PHASE 0: Preflight - abort before touching anything if we can't succeed
#
echo ""
echo -e "${BOLD}+==========================================+${NC}"
echo -e "${BOLD}|   Aquarian Kiosk Installer - Preflight    |${NC}"
echo -e "${BOLD}+==========================================+${NC}"
echo ""

PREFLIGHT_FAIL=0

# Must be root
if [ "$EUID" -ne 0 ]; then
    fail "Must run with sudo: sudo bash $0"
    exit 1
fi
ok "Running as root"

# Must detect a non-root user
if [ "$KIOSK_USER" = "root" ] || [ -z "$KIOSK_HOME" ]; then
    fail "Could not detect non-root user. Run as: sudo bash $0"
    exit 1
fi
ok "Detected user: ${KIOSK_USER} (home: ${KIOSK_HOME})"

# Home directory must exist
if [ ! -d "$KIOSK_HOME" ]; then
    fail "Home directory ${KIOSK_HOME} does not exist"
    PREFLIGHT_FAIL=1
fi

# Internet connectivity (needed for cpanm)
if ! curl -fsS --max-time 5 https://cpan.metacpan.org/ >/dev/null 2>&1; then
    if ! wget -q --timeout=5 --spider https://cpan.metacpan.org/ 2>/dev/null; then
        fail "No internet connectivity - required for installing Perl modules"
        PREFLIGHT_FAIL=1
    fi
fi
[ $PREFLIGHT_FAIL -eq 0 ] && ok "Internet connectivity"

# apt must be functional
if ! command -v apt-get &>/dev/null; then
    fail "apt-get not found - this installer requires Debian/Ubuntu"
    PREFLIGHT_FAIL=1
else
    ok "apt-get available"
fi

# Check that required project files exist
for f in kiosk-aquarium.sh gdm3-no-tty1-conflict.conf aquarian-idle-watcher.sh; do
    if [ ! -f "${SCRIPT_DIR}/${f}" ]; then
        fail "Missing project file: ${f}"
        PREFLIGHT_FAIL=1
    fi
done
[ $PREFLIGHT_FAIL -eq 0 ] && ok "Project files present"

# Check for systemd
if ! command -v systemctl &>/dev/null; then
    fail "systemd not found — this installer requires systemd"
    PREFLIGHT_FAIL=1
else
    ok "systemd available"
fi

# Check for dbus-monitor (needed for idle watcher)
if ! command -v dbus-monitor &>/dev/null; then
    warn "dbus-monitor not found — idle watcher won't work"
    warn "Install: sudo apt install dbus"
else
    ok "dbus-monitor available"
fi

# Check for a display manager (gdm3 or gdm)
if ! systemctl list-unit-files gdm.service &>/dev/null && \
   ! systemctl list-unit-files gdm3.service &>/dev/null; then
    warn "gdm3/gdm not detected - unlock will not switch to graphical login"
    warn "Install gdm3 first: sudo apt install gdm3"
    echo ""
    read -rp "  Continue anyway? (y/N): " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo "  Aborted."
        exit 1
    fi
else
    ok "Display manager detected"
fi

# Warn about SSH
if ! systemctl is-active --quiet sshd 2>/dev/null && \
   ! systemctl is-active --quiet ssh 2>/dev/null; then
    echo ""
    warn "${YELLOW}SSH does not appear to be running!${NC}"
    warn "If this install fails, SSH is your recovery path."
    warn "Set up SSH first: sudo apt install openssh-server && sudo systemctl enable --now ssh"
    echo ""
    read -rp "  Continue without SSH? (y/N): " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo "  Aborted. Install SSH first, then re-run."
        exit 1
    fi
else
    SSH_PORT=$(ss -tlnp 2>/dev/null | awk '/sshd/ {match($4, /:([0-9]+)$/, a); print a[1]; exit}')
    ok "SSH is running${SSH_PORT:+ (port ${SSH_PORT})}"
fi

# Final preflight gate
if [ $PREFLIGHT_FAIL -gt 0 ]; then
    echo ""
    fail "Preflight failed - fix the issues above before running."
    exit 1
fi

echo ""
echo -e "${GREEN}Preflight passed.${NC} Installing in 3 seconds... (Ctrl+C to abort)"
sleep 3
echo ""

#
# PHASE 1: Install
#

echo -e "${BOLD}[1/10] Installing system dependencies...${NC}"
apt-get install -y libcurses-perl cpanminus || {
    fail "apt-get failed - check your package sources"
    exit 1
}
ok "libcurses-perl, cpanminus installed"

echo -e "${BOLD}[2/10] Installing asciiquarium...${NC}"
if [ -f "${SCRIPT_DIR}/asciiquarium" ]; then
    cp "${SCRIPT_DIR}/asciiquarium" /usr/local/bin/asciiquarium
    ok "Copied patched asciiquarium from project directory"
else
    curl -fsSL "https://raw.githubusercontent.com/cmatsuoka/asciiquarium/master/asciiquarium" \
        -o /usr/local/bin/asciiquarium || {
        fail "Failed to download asciiquarium"
        exit 1
    }
    perl -i -0pe 's/(use warnings;)/$1\nuse Time::HiRes qw(sleep);/' /usr/local/bin/asciiquarium
    perl -i -pe 's/(\$anim->animate\(\) unless\(\$paused\);)/$1\n\t\t\tsleep(0.12);/' /usr/local/bin/asciiquarium
    ok "Downloaded and patched asciiquarium"
fi
chmod 755 /usr/local/bin/asciiquarium

echo -e "${BOLD}[3/10] Installing Term::Animation Perl module...${NC}"
# Initialize local::lib for the kiosk user BEFORE installing modules
sudo -u "$KIOSK_USER" cpanm --quiet --local-lib="${KIOSK_HOME}/perl5" local::lib || {
    fail "cpanm failed to install local::lib"
    exit 1
}
ok "local::lib configured in ${KIOSK_HOME}/perl5"

# Now install Term::Animation with local::lib enabled
sudo -u "$KIOSK_USER" bash -c 'eval $(perl -I ~/perl5/lib/perl5 -Mlocal::lib) && cpanm --quiet Term::Animation' || {
    fail "cpanm failed to install Term::Animation"
    fail "Try manually: sudo -u $KIOSK_USER cpanm Term::Animation"
    exit 1
}
ok "Term::Animation installed"

echo -e "${BOLD}[4/10] Verifying asciiquarium runs...${NC}"
PERL5LIB="${KIOSK_HOME}/perl5/lib/perl5:${KIOSK_HOME}/perl5/lib/perl5/${PERL_VERSION}" TERM=linux \
    timeout 2 sudo -u "$KIOSK_USER" bash -c 'eval $(perl -I ~/perl5/lib/perl5 -Mlocal::lib) && perl -c /usr/local/bin/asciiquarium' 2>&1 || {
    fail "asciiquarium failed syntax check — Perl dependencies may be missing"
    exit 1
}
ok "asciiquarium syntax OK"

echo -e "${BOLD}[5/10] Installing kiosk script...${NC}"
sed "s|^KIOSK_USER=.*|KIOSK_USER=\"${KIOSK_USER}\"|" "${SCRIPT_DIR}/kiosk-aquarium.sh" > "$KIOSK_SCRIPT"
chmod 755 "$KIOSK_SCRIPT"
ok "Installed to ${KIOSK_SCRIPT}"

echo -e "${BOLD}[6/10] Setting up TTY1 auto-login for ${KIOSK_USER}...${NC}"
mkdir -p "$GETTY_DIR"
cat > "${GETTY_DIR}/autologin.conf" << EOF

[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin ${KIOSK_USER} --noclear %I \$TERM
EOF
ok "getty@tty1 autologin configured"

echo -e "${BOLD}[7/10] Adding kiosk launch to .bash_profile (TTY1 only)...${NC}"
if ! grep -q "kiosk-aquarium" "$PROFILE" 2>/dev/null; then
cat >> "$PROFILE" << 'KIOSK_EOF'

if [ "$(tty)" = "/dev/tty1" ] && [ -x /usr/local/bin/kiosk-aquarium ]; then
    /usr/local/bin/kiosk-aquarium || {
        echo "Kiosk crashed - dropping to shell. Check logs: journalctl -t kiosk-locker"$
        export TERM="${TERM:-linux}"$
    }
fi
KIOSK_EOF

    chown "${KIOSK_USER}:${KIOSK_USER}" "$PROFILE"
    ok "Added to ${PROFILE}"
else
    ok "Already present in ${PROFILE}"
fi

echo -e "${BOLD}[8/10] Patching gdm3 to not conflict with TTY1...${NC}"
mkdir -p /etc/systemd/system/gdm3.service.d
cp "${SCRIPT_DIR}/gdm3-no-tty1-conflict.conf" \
    /etc/systemd/system/gdm3.service.d/no-tty1-conflict.conf
ok "gdm3 override installed"

echo -e "${BOLD}[9/10] Installing Aquarian idle watcher...${NC}"
WATCHER_DIR="${KIOSK_HOME}/.config/systemd/user"
mkdir -p "$WATCHER_DIR"

# Copy watcher script to a stable location
WATCHER_INSTALL_DIR="${KIOSK_HOME}/.local/share/aquarian"
mkdir -p "$WATCHER_INSTALL_DIR"
cp "${SCRIPT_DIR}/aquarian-idle-watcher.sh" "${WATCHER_INSTALL_DIR}/aquarian-idle-watcher.sh"
chmod +x "${WATCHER_INSTALL_DIR}/aquarian-idle-watcher.sh"
chown -R "${KIOSK_USER}:${KIOSK_USER}" "$WATCHER_INSTALL_DIR"

# Create systemd user service
cat > "${WATCHER_DIR}/aquarian-watcher.service" << EOF
[Unit]
Description=Aquarian Idle Watcher — switches to TTY1 on screen lock
After=gnome-session.target graphical-session.target

[Service]
Type=simple
ExecStart=${WATCHER_INSTALL_DIR}/aquarian-idle-watcher.sh
Restart=on-failure
RestartSec=5
Environment=STOP_GDM_ON_LOCK=true

[Install]
WantedBy=graphical-session.target
EOF
chown -R "${KIOSK_USER}:${KIOSK_USER}" "$WATCHER_DIR"

# Enable the watcher for the user
sudo -u "$KIOSK_USER" XDG_RUNTIME_DIR="/run/user/$(id -u "$KIOSK_USER")" \
    systemctl --user daemon-reload 2>/dev/null || true
sudo -u "$KIOSK_USER" XDG_RUNTIME_DIR="/run/user/$(id -u "$KIOSK_USER")" \
    systemctl --user enable aquarian-watcher.service 2>/dev/null || true
ok "Idle watcher installed and enabled (follows GNOME screen lock settings)"

echo -e "${BOLD}[10/10] Setting up sudoers, disabling gdm3, reloading systemd...${NC}"
cat > /etc/sudoers.d/kiosk << EOF
${KIOSK_USER} ALL=(ALL) NOPASSWD: /usr/bin/systemctl start gdm3
${KIOSK_USER} ALL=(ALL) NOPASSWD: /usr/bin/systemctl start gdm
${KIOSK_USER} ALL=(ALL) NOPASSWD: /usr/bin/systemctl stop gdm3
${KIOSK_USER} ALL=(ALL) NOPASSWD: /usr/bin/systemctl stop gdm
${KIOSK_USER} ALL=(ALL) NOPASSWD: /usr/bin/systemctl start getty@tty1.service
${KIOSK_USER} ALL=(ALL) NOPASSWD: /usr/bin/systemctl daemon-reload
${KIOSK_USER} ALL=(ALL) NOPASSWD: /usr/bin/chvt
EOF
chmod 440 /etc/sudoers.d/kiosk
ok "Sudoers rules installed"

systemctl disable gdm3 2>/dev/null || systemctl disable gdm 2>/dev/null || true
systemctl stop gdm3 2>/dev/null || systemctl stop gdm 2>/dev/null || true
systemctl daemon-reload
systemctl restart "getty@tty1.service"
ok "systemd reloaded, getty@tty1 restarted"

#
# PHASE 2: Post-install verification
#
echo ""
echo -e "${BOLD}Post-install verification:${NC}"
VERIFY_FAIL=0

systemctl is-active --quiet getty@tty1.service && ok "getty@tty1 is running" || { fail "getty@tty1 is not running"; VERIFY_FAIL=1; }
[ -x /usr/local/bin/asciiquarium ] && ok "/usr/local/bin/asciiquarium executable" || { fail "asciiquarium not executable"; VERIFY_FAIL=1; }
[ -x "$KIOSK_SCRIPT" ] && ok "${KIOSK_SCRIPT} executable" || { fail "kiosk script not executable"; VERIFY_FAIL=1; }
[ -f "${GETTY_DIR}/autologin.conf" ] && ok "autologin.conf present" || { fail "autologin.conf missing"; VERIFY_FAIL=1; }
[ -f /etc/systemd/system/gdm3.service.d/no-tty1-conflict.conf ] && ok "gdm3 override present" || { fail "gdm3 override missing"; VERIFY_FAIL=1; }
[ -f /etc/sudoers.d/kiosk ] && ok "sudoers rules present" || { fail "sudoers missing"; VERIFY_FAIL=1; }
grep -q "kiosk-aquarium" "$PROFILE" 2>/dev/null && ok ".bash_profile hook present" || { fail ".bash_profile hook missing"; VERIFY_FAIL=1; }
[ -x "${WATCHER_INSTALL_DIR}/aquarian-idle-watcher.sh" ] && ok "idle watcher installed" || { fail "idle watcher missing"; VERIFY_FAIL=1; }
[ -f "${WATCHER_DIR}/aquarian-watcher.service" ] && ok "watcher service unit present" || { fail "watcher service missing"; VERIFY_FAIL=1; }

echo ""
if [ $VERIFY_FAIL -eq 0 ]; then
    echo -e "${GREEN}${BOLD} Aquarian installed successfully!${NC}"
else
    echo -e "${YELLOW}${BOLD} Installed with warnings — review above.${NC}"
fi

echo ""
echo "  On next login/reboot:"
echo "  -> TTY1 auto-logs in as ${KIOSK_USER}"
echo "  -> Aquarian launches as a kiosk lock screen"
echo "  -> Any keypress prompts for password"
echo "  -> 3 failed attempts -> back to Aquarian"
echo "  -> Correct password -> starts gdm3 on TTY2+, switches to it"
echo "  -> Desktop idle -> GNOME lock triggers -> back to Aquarian"
echo "  -> Logging out of GNOME -> back to TTY1 (kiosk restarts)"
echo ""
echo "  Idle timeout follows GNOME Settings -> Privacy -> Screen Lock."
echo "  SSH and other TTYs are unaffected."
echo "  To test now: switch to TTY1 with Ctrl+Alt+F1"
echo ""
echo "  Trouble? See README.md → Troubleshooting section."
echo "  Recovery: ssh ${KIOSK_USER}@<this-machine>"
echo "  Rebooting in 10 seconds to start the kiosk..."
echo "  Press Ctrl+C to cancel and reboot manually later."
echo ""
sleep 10
reboot

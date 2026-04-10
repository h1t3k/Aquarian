# Aquarian

A lock screen for Debian/Linux that replaces the standard login and screensaver with a terminal aquarium. Boot straight to fish, unlock to desktop, idle back to fish.

---

## Before You Install

**Set up SSH first.** If anything goes wrong during or after installation, SSH is how you recover. Don't skip this.

```bash
sudo apt install openssh-server
sudo systemctl enable --now ssh

# Verify it's running
sudo systemctl status ssh

# Note your IP
ip addr show | grep "inet " | grep -v 127.0.0.1
```

**Test SSH from another device before proceeding:**
```bash
ssh your-username@your-ip
```

If you can't SSH in, **do not continue** until you can.

---

## How It Works

```
Boot → TTY1 auto-login → Aquarian
                              ↓ (any keypress)
                         Password prompt (3 attempts, 30s timeout)
                              ↓ (correct password)
                         gdm3 starts on TTY2+ → desktop
                              ↓ (desktop idle / GNOME lock)
                         Back to Aquarian on TTY1
                              ↓ (logout from desktop)
                         Back to Aquarian on TTY1
```

- The aquarium runs on **TTY1** as your user (auto-login via getty)
- Authentication uses `su` against your system password
- After unlock, **gdm3** starts on a separate virtual terminal (TTY2+)
- **Idle watcher** monitors GNOME's screen lock signal via D-Bus — when idle timeout triggers, it switches back to TTY1 automatically
- Idle timeout is controlled by **GNOME Settings → Privacy → Screen Lock** — no separate config
- SSH and other TTYs are **completely unaffected**
- If the aquarian script ever crashes, you drop to a shell — never a black screen

---

## Install

```bash
cd aquarian
sudo bash setup-kiosk.sh
```

That's it. The installer:
1. Detects your username automatically (no config needed)
2. Runs a full preflight check before touching anything
3. Checks for SSH, internet, systemd, gdm3, dbus — warns or aborts if missing
4. Installs the idle watcher as a systemd user service
5. Verifies everything after install

Reboot or `Ctrl+Alt+F1` to see your aquarium.

---

## What Gets Installed

| Component | Location | Purpose |
|-----------|----------|---------|
| asciiquarium | `/usr/local/bin/asciiquarium` | Patched Perl script (frame-rate capped) |
| kiosk-aquarium | `/usr/local/bin/kiosk-aquarium` | Lock screen looper + auth |
| idle watcher | `~/.local/share/aquarian/aquarian-idle-watcher.sh` | Switches to TTY1 on GNOME lock |
| watcher service | `~/.config/systemd/user/aquarian-watcher.service` | Auto-starts watcher with desktop |
| autologin.conf | `/etc/systemd/system/getty@tty1.service.d/` | Auto-login on TTY1 |
| no-tty1-conflict.conf | `/etc/systemd/system/gdm3.service.d/` | Keeps gdm3 off TTY1 |
| sudoers | `/etc/sudoers.d/kiosk` | NOPASSWD for gdm3/chvt/getty only |
| .bash_profile hook | `~/.bash_profile` | Launches aquarian on TTY1 only |

### Dependencies (installed automatically)
- `libcurses-perl` — terminal UI for Perl
- `cpanminus` — Perl module installer
- `Term::Animation` — installed to `~/perl5` via cpanm
- `dbus-monitor` — usually pre-installed; needed for idle watcher

---

## Idle Timeout

Aquarian's idle watcher follows your GNOME settings — no separate config file.

**To change when it kicks in:**
- GNOME Settings → Privacy → Screen Lock → adjust the timer
- Or via CLI: `gsettings set org.gnome.desktop.session idle-delay 1800` (30 min)

**To disable idle-to-aquarium:**
- Turn off Screen Lock in GNOME Settings (watcher stays installed but does nothing)

**To test immediately:**
```bash
dbus-send --session --type=method_call \
  --dest=org.gnome.ScreenSaver /org/gnome/ScreenSaver \
  org.gnome.ScreenSaver.Lock
```

---

## Troubleshooting

### 🚨 I'm locked out (black screen / no login)

**Don't panic.** SSH still works.

```bash
# From another device:
ssh your-username@your-machine-ip

# Option 1: Disable aquarian and get a normal login
sed -i 's|/usr/local/bin/kiosk-aquarium|#/usr/local/bin/kiosk-aquarium|' ~/.bash_profile
sudo systemctl restart getty@tty1.service

# Option 2: Just start the desktop
sudo systemctl start gdm3
sudo chvt 2
```

### Aquarian doesn't appear (just a cursor)

Terminal type isn't set. The current script sets `TERM=linux` automatically, but if you see this on an older install:

```bash
ssh your-username@your-machine-ip
grep "TERM" /usr/local/bin/kiosk-aquarium
# If missing, re-run: sudo bash setup-kiosk.sh
```

### Password prompt doesn't appear after keypress

```bash
journalctl -t kiosk-locker --no-pager -n 20
```

### gdm3 doesn't start after unlock

```bash
dpkg -l | grep gdm
systemctl status gdm3
sudo systemctl start gdm3
```

### Idle watcher not switching to Aquarian

```bash
# Check watcher status
systemctl --user status aquarian-watcher.service

# Check GNOME lock settings
gsettings get org.gnome.desktop.session idle-delay
gsettings get org.gnome.desktop.screensaver lock-enabled

# Test lock signal manually
dbus-send --session --type=method_call \
  --dest=org.gnome.ScreenSaver /org/gnome/ScreenSaver \
  org.gnome.ScreenSaver.Lock

# Check watcher logs
journalctl --user -u aquarian-watcher.service --no-pager -n 20
```

### Fish zoom at light speed (no frame cap)

```bash
grep "Time::HiRes" /usr/local/bin/asciiquarium
grep "sleep(0.12)" /usr/local/bin/asciiquarium
# If missing, re-run setup-kiosk.sh
```

---

## Uninstall

```bash
# Stop and disable idle watcher
systemctl --user stop aquarian-watcher.service
systemctl --user disable aquarian-watcher.service
rm -f ~/.config/systemd/user/aquarian-watcher.service
rm -rf ~/.local/share/aquarian

# Remove kiosk hook from bash_profile
sed -i '/kiosk-aquarium/,+6d' ~/.bash_profile

# Remove systemd overrides
sudo rm -f /etc/systemd/system/getty@tty1.service.d/autologin.conf
sudo rm -f /etc/systemd/system/gdm3.service.d/no-tty1-conflict.conf
sudo rm -f /etc/sudoers.d/kiosk

# Remove binaries
sudo rm -f /usr/local/bin/kiosk-aquarium
sudo rm -f /usr/local/bin/asciiquarium

# Re-enable gdm3 at boot
sudo systemctl daemon-reload
sudo systemctl enable gdm3
sudo systemctl restart gdm3
```

---

## Security Notes

- Aquarian script runs as your user, not root
- Sudoers rules scoped to **only** gdm3 start/stop, chvt, getty restart, daemon-reload
- Passwords never stored or logged — unset immediately after auth
- Auth uses `su -c "true"` through PAM
- All login attempts logged via `logger -t kiosk-locker`
- `.bash_profile` hook only triggers on TTY1 — SSH unaffected
- Idle watcher runs as a user service — no root required
- If Aquarian crashes → shell fallback, never a brick

---

## License

Do whatever you want with it. 🐟

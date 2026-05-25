#!/bin/bash
# setup.sh — Run once inside unifi-os shell to install monit on a UDM
# and wire up automatic reinstallation after firmware updates.
#
# Usage:
#   ssh root@<udm-ip>
#   unifi-os shell
#   bash <(curl -fsSL https://raw.githubusercontent.com/kayvanaarssen/udm-monit/main/setup.sh)

set -euo pipefail

PERSIST_DIR="/etc/monit"
BIN_CACHE="$PERSIST_DIR/bin"
REINSTALL_SCRIPT="$PERSIST_DIR/reinstall.sh"
UNIT_CACHE="$PERSIST_DIR/monit-udm-boot.service"
UNIT_DEST="/etc/systemd/system/monit-udm-boot.service"
ON_BOOT_DIR="/data/on_boot.d"
ON_BOOT_SCRIPT="$ON_BOOT_DIR/10-monit.sh"

# ── Sanity checks ────────────────────────────────────────────────────────────

if command -v unifi-os > /dev/null 2>&1; then
    echo "ERROR: Run this script inside the UniFi OS shell."
    echo "       First run:  unifi-os shell"
    exit 1
fi

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Run as root."
    exit 1
fi

# ── Install monit ────────────────────────────────────────────────────────────

echo "[1/5] Installing monit via apt..."
apt-get update -qq
apt-get install -y monit

MONIT_BIN=$(command -v monit)
echo "      OK: $MONIT_BIN  ($(monit --version 2>&1 | head -1))"

# ── Cache the binary in /etc/monit/ (persists across firmware updates) ───────

echo "[2/5] Caching binary to $BIN_CACHE ..."
mkdir -p "$BIN_CACHE"
cp "$MONIT_BIN" "$BIN_CACHE/monit"
chmod +x "$BIN_CACHE/monit"

# Also stash the .deb in /data/ for offline reinstall
mkdir -p /data/monit
DEB=$(find /var/cache/apt/archives -name "monit_*.deb" 2>/dev/null | head -1 || true)
if [ -n "$DEB" ]; then
    cp "$DEB" /data/monit/monit.deb
    echo "      Cached .deb to /data/monit/monit.deb"
fi

# ── Write the persistent reinstall script ────────────────────────────────────

echo "[3/5] Writing $REINSTALL_SCRIPT ..."
cat > "$REINSTALL_SCRIPT" << 'REINSTALL'
#!/bin/bash
# reinstall.sh — Runs on every boot. Ensures monit is installed and running.
# Stored in /etc/monit/ which persists across UDM firmware updates.

PERSIST_DIR="/etc/monit"
BIN_CACHE="$PERSIST_DIR/bin/monit"
UNIT_CACHE="$PERSIST_DIR/monit-udm-boot.service"
UNIT_DEST="/etc/systemd/system/monit-udm-boot.service"
LOG="/var/log/monit-reinstall.log"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S')  $*" | tee -a "$LOG"; }

log "=== monit boot check ==="

# Restore systemd unit if it was wiped by a firmware update
if [ ! -f "$UNIT_DEST" ] && [ -f "$UNIT_CACHE" ]; then
    log "Systemd unit missing — restoring"
    cp "$UNIT_CACHE" "$UNIT_DEST"
    systemctl daemon-reload
    systemctl enable monit-udm-boot.service 2>/dev/null || true
fi

# Check if monit binary is present
if command -v monit > /dev/null 2>&1; then
    log "monit binary OK at $(command -v monit)"
else
    log "monit binary missing — reinstalling..."

    # 1. Try cached .deb (no internet required)
    if [ -f /data/monit/monit.deb ]; then
        log "Installing from /data/monit/monit.deb"
        dpkg -i /data/monit/monit.deb >> "$LOG" 2>&1 || true
        apt-get install -f -y >> "$LOG" 2>&1 || true
    fi

    # 2. Fall back to apt
    if ! command -v monit > /dev/null 2>&1; then
        log "Trying apt install..."
        apt-get update -qq >> "$LOG" 2>&1 || true
        apt-get install -y monit >> "$LOG" 2>&1 || true
    fi

    # 3. Last resort: copy cached binary directly
    if ! command -v monit > /dev/null 2>&1 && [ -f "$BIN_CACHE" ]; then
        log "Copying cached binary to /usr/bin/monit"
        cp "$BIN_CACHE" /usr/bin/monit
        chmod +x /usr/bin/monit
    fi

    if command -v monit > /dev/null 2>&1; then
        log "Reinstalled: $(monit --version 2>&1 | head -1)"
        cp "$(command -v monit)" "$BIN_CACHE"
    else
        log "ERROR: could not reinstall monit"
        exit 1
    fi
fi

# Ensure monit service is running
if ! systemctl is-active --quiet monit 2>/dev/null; then
    log "Starting monit service..."
    systemctl enable monit 2>/dev/null || true
    systemctl start monit 2>/dev/null || true
fi

log "monit running (PID: $(systemctl show -p MainPID --value monit 2>/dev/null || echo '?'))"
REINSTALL

chmod +x "$REINSTALL_SCRIPT"

# ── Write and install the systemd unit ───────────────────────────────────────

echo "[4/5] Installing systemd unit..."
cat > "$UNIT_CACHE" << 'UNIT'
[Unit]
Description=Monit auto-reinstall after UDM firmware update
After=network-online.target
Wants=network-online.target
Before=monit.service

[Service]
Type=oneshot
ExecStart=/etc/monit/reinstall.sh
RemainAfterExit=yes
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
UNIT

cp "$UNIT_CACHE" "$UNIT_DEST"
systemctl daemon-reload
systemctl enable monit-udm-boot.service
systemctl start monit-udm-boot.service

# ── on_boot.d hook (belt-and-suspenders for on-boot-script users) ────────────

if [ -d "$ON_BOOT_DIR" ]; then
    echo "[5/5] Writing $ON_BOOT_SCRIPT ..."
    cat > "$ON_BOOT_SCRIPT" << 'ONBOOT'
#!/bin/sh
[ -x /etc/monit/reinstall.sh ] && /etc/monit/reinstall.sh
ONBOOT
    chmod +x "$ON_BOOT_SCRIPT"
else
    echo "[5/5] /data/on_boot.d not found — skipping on-boot-script hook"
fi

# ── Summary ───────────────────────────────────────────────────────────────────

echo ""
echo "Done. Persistent files written to $PERSIST_DIR:"
echo "  bin/monit                  cached binary"
echo "  reinstall.sh               boot/reinstall script"
echo "  monit-udm-boot.service     systemd unit (source, rebuilt if wiped)"
echo ""
echo "After a firmware update monit reinstalls itself on the next boot."
echo "To trigger immediately: bash /etc/monit/reinstall.sh"
echo ""
systemctl status monit --no-pager -l || true

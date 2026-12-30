#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RULES_DST="/etc/udev/rules.d/60-hanvgamepad.rules"
LEGACY_RULES_DST="/etc/udev/rules.d/99-hanvgamepad.rules"
MODULES_DST="/etc/modules-load.d/hanvgamepad.conf"

usage() {
    cat <<'EOF'
Usage: sudo bash setup-uinput.sh [--remove]

Install or remove Linux uinput permissions and module auto-load configuration
for HanVGamepad.

Options:
  --remove    Remove installed udev rule and modules-load configuration
  -h, --help  Show this help message
EOF
}

require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        echo "Error: this script must be run as root (e.g. sudo bash $0 $*)." >&2
        exit 1
    fi
}

reload_uinput_udev() {
    if command -v udevadm >/dev/null 2>&1; then
        udevadm control --reload-rules || true
        udevadm trigger --subsystem-match=misc --sysname-match=uinput || true
    fi
}

ORIG_ARGS=("$@")
MODE="install"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --remove)
            MODE="remove"
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

require_root "${ORIG_ARGS[@]}"

if [ "$MODE" = "remove" ]; then
    rm -f "$RULES_DST" "$MODULES_DST"
    reload_uinput_udev
    echo "[HanVGamepad] Removed $RULES_DST and $MODULES_DST."
    echo "[HanVGamepad] Note: the uinput kernel module was left loaded."
    exit 0
fi

# Install modules-load entry
mkdir -p "$(dirname "$MODULES_DST")"
if [ -f "$SCRIPT_DIR/hanvgamepad.conf" ]; then
    install -m 0644 "$SCRIPT_DIR/hanvgamepad.conf" "$MODULES_DST"
else
    printf 'uinput\n' > "$MODULES_DST"
    chmod 0644 "$MODULES_DST"
fi

# Install udev rule (numbered <= 70 so TAG+="uaccess" is applied by 73-seat-late.rules)
mkdir -p "$(dirname "$RULES_DST")"
if [ -f "$SCRIPT_DIR/60-hanvgamepad.rules" ]; then
    install -m 0644 "$SCRIPT_DIR/60-hanvgamepad.rules" "$RULES_DST"
else
    printf '%s\n' 'KERNEL=="uinput", SUBSYSTEM=="misc", OPTIONS+="static_node=uinput", TAG+="uaccess", GROUP="input", MODE="0660"' > "$RULES_DST"
    chmod 0644 "$RULES_DST"
fi

if [ -f "$LEGACY_RULES_DST" ]; then
    echo "[HanVGamepad] Note: legacy rule found at $LEGACY_RULES_DST (consider removing it)."
fi

if command -v modprobe >/dev/null 2>&1; then
    modprobe uinput || true
fi

reload_uinput_udev

echo "[HanVGamepad] uinput permissions configured:"
echo "  - $MODULES_DST"
echo "  - $RULES_DST"
if [ -e /dev/uinput ]; then
    ls -l /dev/uinput
fi
echo "[HanVGamepad] If your session still lacks access, re-login or run: sudo usermod -aG input <your-user>"

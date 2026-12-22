#!/usr/bin/env bash
# ==============================================================================
# Standard Tailscale Installer — macOS (Apple Silicon & Intel)
# Usage:
#   Interactive login : bash install-tailscale-macos.sh
#   Zero-touch key    : TS_AUTHKEY="tskey-auth-..." bash install-tailscale-macos.sh
#   Custom hostname   : TS_HOSTNAME="mac-studio" bash install-tailscale-macos.sh
# ==============================================================================
set -euo pipefail

TS_AUTHKEY="${TS_AUTHKEY:-}"
TS_HOSTNAME="${TS_HOSTNAME:-}"
TS_PKG_URL="https://pkgs.tailscale.com/stable/Tailscale-latest-macos.pkg"

log() { printf '\n\033[1;36m[Tailscale-macOS]\033[0m %s\n' "$*"; }

if [[ ! -d "/Applications/Tailscale.app" ]]; then
  if command -v brew &>/dev/null; then
    log "Installing Tailscale via Homebrew Cask..."
    brew install --cask tailscale
  else
    log "Downloading official Tailscale macOS installer package..."
    TMP_PKG="$(mktemp /tmp/Tailscale-XXXXXX.pkg)"
    curl -fsSL -L "${TS_PKG_URL}" -o "${TMP_PKG}"
    log "Installing Tailscale.app (administrator password may be requested)..."
    sudo installer -pkg "${TMP_PKG}" -target /
    rm -f "${TMP_PKG}"
  fi
else
  log "Tailscale.app is already installed."
fi

# Ensure CLI symlink is available in /usr/local/bin/tailscale
TS_BIN="/Applications/Tailscale.app/Contents/MacOS/Tailscale"
if [[ -x "${TS_BIN}" && ! -e "/usr/local/bin/tailscale" ]]; then
  log "Creating CLI symlink /usr/local/bin/tailscale..."
  sudo mkdir -p /usr/local/bin
  sudo ln -sf "${TS_BIN}" /usr/local/bin/tailscale
fi

log "Launching Tailscale.app..."
open -a Tailscale
sleep 3

UP_ARGS=("--accept-dns=true")
[[ -n "${TS_AUTHKEY}" ]] && UP_ARGS+=("--authkey=${TS_AUTHKEY}")
[[ -n "${TS_HOSTNAME}" ]] && UP_ARGS+=("--hostname=${TS_HOSTNAME}")

log "Connecting to Tailscale tailnet..."
"${TS_BIN}" up "${UP_ARGS[@]}" || true

echo ""
log "Current Tailscale status:"
"${TS_BIN}" status || true
echo ""
echo "Admin Console: https://console.tailscale.com/admin/machines"

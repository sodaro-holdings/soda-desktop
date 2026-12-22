#!/usr/bin/env bash
# ==============================================================================
# Standard Tailscale Installer — Ubuntu / Debian / Kali / Linux
# Usage:
#   Interactive login : sudo bash install-tailscale-linux.sh
#   Zero-touch key    : sudo TS_AUTHKEY="tskey-auth-..." bash install-tailscale-linux.sh
#   Custom hostname   : sudo TS_HOSTNAME="cyber-laptop" TS_SSH=1 bash install-tailscale-linux.sh
# ==============================================================================
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Please run as root: sudo bash $0"
  exit 1
fi

TS_AUTHKEY="${TS_AUTHKEY:-}"
TS_HOSTNAME="${TS_HOSTNAME:-$(hostname)}"
TS_SSH="${TS_SSH:-1}"

log() { printf '\n\033[1;36m[Tailscale-Linux]\033[0m %s\n' "$*"; }

if ! command -v tailscale &>/dev/null; then
  log "Installing Tailscale via official Linux repository..."
  curl -fsSL https://tailscale.com/install.sh | sh
else
  log "Tailscale is already installed ($(tailscale version | head -n 1))."
fi

log "Enabling tailscaled systemd service on boot..."
systemctl enable --now tailscaled

UP_ARGS=("--accept-dns=true" "--hostname=${TS_HOSTNAME}")
[[ "${TS_SSH}" == "1" ]] && UP_ARGS+=("--ssh")
[[ -n "${TS_AUTHKEY}" ]] && UP_ARGS+=("--authkey=${TS_AUTHKEY}")

log "Bringing up Tailscale..."
tailscale up "${UP_ARGS[@]}"

echo ""
log "Connected! Tailscale IPv4: $(tailscale ip -4 2>/dev/null || echo 'pending')"
tailscale status || true
echo ""
echo "Admin Console: https://console.tailscale.com/admin/machines"

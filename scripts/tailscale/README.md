# Standard Tailscale Fleet Installer & Links

Standardized one-command Tailscale setup across **macOS**, **Ubuntu / Linux**, **Windows**, and mobile devices.

- **Admin Console (Machines):** https://console.tailscale.com/admin/machines
- **Generate Reusable Auth Key (zero-click fleet onboarding):** https://console.tailscale.com/admin/settings/keys

---

## Direct One-Liner Installs (Public GitHub)

### macOS (Apple Silicon & Intel)
```bash
curl -fsSL https://raw.githubusercontent.com/sodaro-holdings/soda-desktop/main/scripts/tailscale/install-tailscale-macos.sh | bash
```

### Ubuntu / Debian / Kali / Linux (Servers & Laptops — enables `tailscaled` + Tailscale SSH on boot)
```bash
curl -fsSL https://raw.githubusercontent.com/sodaro-holdings/soda-desktop/main/scripts/tailscale/install-tailscale-linux.sh | sudo bash
```

### Windows 10 / 11 (PowerShell as Administrator)
```powershell
irm https://raw.githubusercontent.com/sodaro-holdings/soda-desktop/main/scripts/tailscale/install-tailscale-windows.ps1 | iex
```

---

## Zero-Touch Fleet Onboarding (Using a Reusable Auth Key)

1. Open https://console.tailscale.com/admin/settings/keys → **Generate auth key** → toggle **Reusable** (and optionally **Pre-authorized**).
2. Run the same installer on any machine with `TS_AUTHKEY`:

```bash
# Linux / Ubuntu / Datto S4X1 / Cyber-Laptop
curl -fsSL https://raw.githubusercontent.com/sodaro-holdings/soda-desktop/main/scripts/tailscale/install-tailscale-linux.sh | sudo TS_AUTHKEY="tskey-auth-REPLACE_ME" bash

# macOS
curl -fsSL https://raw.githubusercontent.com/sodaro-holdings/soda-desktop/main/scripts/tailscale/install-tailscale-macos.sh | TS_AUTHKEY="tskey-auth-REPLACE_ME" bash
```

```powershell
# Windows PowerShell
$env:TS_AUTHKEY="tskey-auth-REPLACE_ME"; irm https://raw.githubusercontent.com/sodaro-holdings/soda-desktop/main/scripts/tailscale/install-tailscale-windows.ps1 | iex
```

---

## Official Direct Download Links

| Platform | Direct Download Link |
| :--- | :--- |
| **macOS** | https://tailscale.com/download/mac |
| **Linux** | https://tailscale.com/download/linux |
| **Windows** | https://tailscale.com/download/windows |
| **iOS / iPadOS** | https://tailscale.com/download/ios |
| **Android** | https://tailscale.com/download/android |

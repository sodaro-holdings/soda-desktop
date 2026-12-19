# Soda Desktop — AI Dev OS

A full-screen launcher and local AI development OS for this Mac. It keeps the original Soda Desktop live app launcher and adds integrated **AI Studio (Google AI Gemini + local/remote Ollama)**, **Ollama & Models management**, a **Claude Notes vault**, a **Local Files & Git editor**, and an async **zsh Terminal** — running on stock macOS Perl + curl with zero extra dependencies.

## Install / Update
Double-click **Install Soda Desktop.command**. It:
1. copies the runtime (`launcher.pl`, `ai_backend.pl`, `index.html`, `ai-os.css`, `ai-os.js`, `open-ui.sh`) to `~/Library/Application Support/SodaDesktop`
2. syntax-checks `ai_backend.pl` and `launcher.pl`
3. registers two LaunchAgents:
   - `com.sodaro.sodadesktop.server`: the local service (always on, auto-restarts)
   - `com.sodaro.sodadesktop.ui`: opens the dashboard full screen at each login
4. opens the dashboard now

Edited a file here? Re-run the installer to apply it. (Original files were backed up in `backup-before-ai-os/`.)

## Per-Device Configs & Matching Strings
Soda Desktop stores reusable hardware-class presets in `device-configs/<matchString>.json` (synced via iCloud Drive and copied to `~/Library/Application Support/SodaDesktop/device-configs/` on install).

| Matching String | Target Devices | Default Ollama / Hermes Model | Context (`num_ctx` / Hermes) |
|---|---|---|---|
| `arm64-32gb` | Apple Silicon Macs with 24+ GB RAM (e.g., M1 Max 32 GB) | `qwen3.8:27b` | `16384` / `32768` |
| `arm64-16gb` | Apple Silicon Macs with 12–23 GB RAM | `qwen3.8:9b` | `8192` / `16384` |
| `x86_64-8gb` | Intel Macs with ≤10 GB RAM (e.g., Intel i5 / 8 GB / macOS 13.7.8) | `qwen2.5-coder:1.5b` / `hermes3:3b` | `2048` / `4096` |

- **Auto-match on update:** Running `Install Soda Desktop.command` computes `<arch>-<ramTier>` automatically and applies the matching preset while preserving saved API keys.
- **Explicit profile update:** Call with `--profile <matchString>`, e.g.:
  - `bash "$HOME/Documents/Claude/Soda Desktop/Install Soda Desktop.command" --profile arm64-32gb`
  - `bash "$HOME/Documents/Claude/Soda Desktop/Install Soda Desktop.command" --profile x86_64-8gb`
- **From the UI:** Use **Apply `<matchString>`** or **Save Profile** in the **Ollama & Models** tab (or `POST /api/device/apply-profile` / `POST /api/device/save-profile`).

## Views (shortcuts `⌘1`–`⌘7`, Settings `⌘,`)
| Tab | Purpose |
|---|---|
| **Apps** (`⌘1`) | Original Soda Desktop dashboard: live app grid, CPU/RAM/disk stats, command bar, bulk quit confirmations. |
| **AI Studio** (`⌘2`) | Unified chat & web/app builder using **Google AI (Gemini API)**, **Meta Muse (`api.meta.ai`)**, **xAI Grok (`api.x.ai`)**, **Local Mac Ollama**, or **Remote/Ubuntu Ollama**. Attach Claude notes or local files as context, toggle Dev Tools (`<<<FILE_WRITE>>>` / `<<<SHELL>>>` action cards), and preview generated HTML/CSS/JS live inside a sandboxed iframe. |
| **Ollama & Models** (`⌘3`) | Hardware diagnostics, Local vs Remote target switcher (auto-normalizes `/v1`, `/api`, or bare `host:port`), live **Test Typed URL** probe, **Start/Stop Local**, **Check Update / Update Ollama**, OpenAI-compatible `/v1` endpoint copy chip, hardware-tuned defaults, per-model **Update / Delete / Unload**, and recommended local models sized for your Mac's RAM. |
| **Hermes** (`⌘4`) | Nous Research **Hermes Agent** integration: CLI, update status (`.update_check`), & Gateway (`:8642`) status, one-click **Update Hermes (`hermes update`)**, update-policy toggles (`updates.check`, `pre_update_backup`), safe in-place **Save & Patch `~/.hermes/config.yaml` + `.env`** (preserves existing v0.21+ config sections and creates `.bak`), Start/Stop Gateway, and quick one-shot CLI runner. |
| **Claude Notes** (`⌘5`) | Searchable, categorized vault of `~/Documents/Claude/` docs (flags `.icloud` stubs safely), markdown preview/edit, custom notes saved in `~/Documents/Claude/AI-Dev-OS-Notes/`, and one-click **Send to AI Studio**. |
| **Files** (`⌘6`) | Local file explorer & editor with bookmarks, Git branch/status badge, create file/folder, Reveal in Finder, `⌘S` save, HTML live preview, and **Attach to AI**. |
| **Terminal** (`⌘7`) | Async `zsh -lc` command runner with working directory picker, quick-dev chips, history (`↑`/`↓`), stop/cancel support, and exit code/duration reporting. |

## Files
| File | Purpose |
|---|---|
| `launcher.pl` | Local HTTP service on `127.0.0.1:8787`. App scan/status/launch/quit/reveal + delegates AI OS API routes. |
| `ai_backend.pl` | Zero-dependency Perl backend for settings, hardware diagnostics, Ollama proxy, Gemini API proxy, async job runner, Claude Notes, local Files/Git, and zsh Terminal. |
| `index.html` | Unified dashboard shell (Apps + AI Dev OS tabs + preview/settings modals). |
| `ai-os.css` / `ai-os.js` | Styling and client logic for the AI Dev OS modules. |
| `open-ui.sh` | Opens the dashboard in kiosk mode in Chrome, Edge, Brave or Vivaldi (separate profile). Falls back to Safari full screen. |
| `Open Soda Desktop.command` | Reopens the dashboard after you quit it. |
| `Uninstall Soda Desktop.command` | Removes LaunchAgents and runtime files (keeps this folder and logs). |

## Setup Notes
- **Google AI (Gemini) / Meta Muse / xAI Grok:** Click the `⚙` icon (or `⌘,`), paste your API key for any provider, and click **Verify & Load Models**. Keys are saved locally in `~/Library/Application Support/SodaDesktop/ai-os-config.json` with `0600` permissions and sent server-side via `curl --config -` on stdin (never exposed in browser DOM or `ps` argv).
- **Local vs Remote Ollama:** Defaults and model recommendations adapt automatically to this Mac's hardware (e.g., `qwen3.8:27b` on 32 GB Apple Silicon, or 1B–3B models on 8 GB Intel Macs). You can also point **Remote Ollama** at a separate Ubuntu/LAN box (`OLLAMA_HOST=0.0.0.0:11434 ollama serve`).

## Security
- Listens on loopback `127.0.0.1` only and rejects any non-loopback `Host` header (blocks DNS rebinding).
- Every app action and every AI/Ollama/Gemini/Notes/Files/Shell/Settings/Jobs endpoint requires the random per-boot `X-SD-Token` header.
- File and shell access are enabled by default inside the token-protected local UI and can be restricted to specific workspace roots in Settings (`Allow full local machine access`).
- macOS privacy permissions (Documents, Full Disk Access, Automation) are respected as configured in System Settings.
- Generated HTML previews run inside `<iframe sandbox="allow-scripts">`.
- Requests leave this Mac only when you explicitly call **Google AI (Gemini)** or a **Remote Ollama** URL.

## Notes
- "After boot" means after you log in, because LaunchAgents start at login. To launch straight from a cold boot, turn on automatic login in System Settings → Users & Groups. FileVault must be off for this.
- macOS shows a "Background Items Added" notice once. That's expected.
- Exit full screen: **⌘Q** in Chrome/Edge/Brave kiosk mode, **⌃⌘F** in Safari.
- Logs: `~/Library/Logs/SodaDesktop/`. Diagnostics: `perl launcher.pl --list`.

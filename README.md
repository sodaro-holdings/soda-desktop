# Soda-Desktop - AI Dev Dashboard

A full-screen launcher and local AI development OS for this Mac. It keeps the original Soda Desktop live app launcher and adds integrated **AI Studio (Google AI Gemini, Meta Muse, xAI Grok, ChatGPT, DeepSeek, Copilot + local/remote Ollama)**, **Ollama & Models management**, a **Claude Notes vault**, a **Local Files & Git editor**, and an async **zsh Terminal** — running on stock macOS Perl + curl with zero extra dependencies.
> **Windows version:** see [`windows/`](windows/), a Windows PowerShell port with no installs. It has the live app launcher, local AI with Ollama and Hermes Agent, AI Studio, Claude Notes, Files and Terminal, limited to folders you allow. Start with [`windows/README.md`](windows/README.md).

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
| `arm64-16gb` | Apple Silicon Macs with 12–23 GB RAM | `qwen3.5:9b` | `8192` / `16384` |
| `x86_64-16gb` | Intel Macs with 12–23 GB RAM (e.g., Core i9-9880H 16 GB, CPU-only) | `qwen3.5:4b` (+ `gemma4:e4b`) | `8192` / `16384` |
| `x86_64-8gb` | Intel Macs with ≤10 GB RAM (e.g., Intel i5 / 8 GB / macOS 13.7.8) | `qwen2.5-coder:1.5b` / `hermes3:3b` | `2048` / `4096` |

- **Auto-match on update:** Running `Install Soda Desktop.command` computes `<arch>-<ramTier>` automatically and applies the matching preset while preserving saved API keys.
- **Explicit profile update:** Call with `--profile <matchString>`, e.g.:
  - `bash "$HOME/Documents/Claude/Soda Desktop/Install Soda Desktop.command" --profile arm64-32gb`
  - `bash "$HOME/Documents/Claude/Soda Desktop/Install Soda Desktop.command" --profile x86_64-16gb`
  - `bash "$HOME/Documents/Claude/Soda Desktop/Install Soda Desktop.command" --profile x86_64-8gb`
- **From the UI:** Use **Apply `<matchString>`** or **Save Profile** in the **Ollama & Models** tab (or `POST /api/device/apply-profile` / `POST /api/device/save-profile`).

## Theme: Auto, Light, Dark
- **One button** in the header, left of ⚙. Each click cycles **Auto → Light → Dark → Auto**. The icon shows the current mode: half-circle = Auto, sun = Light, moon = Dark.
- **Auto** follows the macOS appearance (System Settings › Appearance) and switches live when macOS does, including Auto appearance at sunset.
- **Remembered:** the choice is kept in the dashboard window and applied before the page paints, so it never flashes the wrong theme.
- **Where it lives:** the light colours are in the `<style id="sd-theme">` block in `index.html`. Pre-theme copies of `index.html` and `ai-os.js` are in `backup-before-theme/`.

## Views (shortcuts `⌘1`–`⌘8`, Settings `⌘,`)
| Tab | Purpose |
|---|---|
| **Apps** (`⌘1`) | Original Soda Desktop dashboard: live app grid, CPU/RAM/disk stats, command bar, bulk quit confirmations. |
| **AI Studio** (`⌘2`) | Unified chat & web/app builder using **Google AI (Gemini API)**, **Meta Muse (`api.meta.ai`)**, **xAI Grok (`api.x.ai`)**, **ChatGPT (`api.openai.com`)**, **DeepSeek (`api.deepseek.com`)**, **Copilot (your OpenAI-compatible endpoint)**, **Local Mac Ollama**, or **Remote/Ubuntu Ollama**. Attach AI skills, Claude notes, or local files as context, toggle Dev Tools (`<<<FILE_WRITE>>>` / `<<<SHELL>>>` action cards), and preview generated HTML/CSS/JS live inside a sandboxed iframe. |
| **Ollama & Models** (`⌘3`) | Hardware diagnostics, Local vs Remote target switcher (auto-normalizes `/v1`, `/api`, or bare `host:port`), live **Test Typed URL** probe, **Start/Stop Local**, **Check Update / Update Ollama**, OpenAI-compatible `/v1` endpoint copy chip, hardware-tuned defaults, per-model **Update / Delete / Unload**, recommended local models sized for your Mac's RAM, and the **Free Claude Code (FCC)** local free-LLM proxy panel (`127.0.0.1:8082/v1`). |
| **Hermes** (`⌘4`) | Nous Research **Hermes Agent** integration: CLI, update status (`.update_check`), & Gateway (`:8642`) status, one-click **Update Hermes (`hermes update`)**, update-policy toggles (`updates.check`, `pre_update_backup`), safe in-place **Save & Patch `~/.hermes/config.yaml` + `.env`** (preserves existing v0.21+ config sections and creates `.bak`), Start/Stop Gateway, and quick one-shot CLI runner. |
| **Skills** (`⌘5`) | Unified **AI Skills** browser & manager indexing `SKILL.md` across `~/.agents/skills`, `~/.claude/skills`, `~/.hermes/skills`, `~/.codex/skills`, and `~/.gemini/antigravity/skills`. Search/filter by tool, preview `SKILL.md`, attach any skill to **AI Studio**, install skill packs (`npx skills add <owner/repo>`), and update installed skills. |
| **Claude Notes** (`⌘6`) | Searchable, categorized vault of `~/Documents/Claude/` docs (flags `.icloud` stubs safely), markdown preview/edit, custom notes saved in `~/Documents/Claude/AI-Dev-OS-Notes/`, and one-click **Send to AI Studio**. |
| **Files** (`⌘7`) | Local file explorer & editor with bookmarks, Git branch/status badge, create file/folder, Reveal in Finder, `⌘S` save, HTML live preview, and **Attach to AI**. |
| **Terminal** (`⌘8`) | Async `zsh -lc` command runner with working directory picker, quick-dev chips, history (`↑`/`↓`), stop/cancel support, and exit code/duration reporting. |

## Files
| File | Purpose |
|---|---|
| `launcher.pl` | Local HTTP service on `127.0.0.1:8787`. App scan/status/launch/quit/reveal + delegates AI OS API routes. |
| `ai_backend.pl` | Zero-dependency Perl backend for settings, hardware diagnostics, Ollama proxy, Gemini / Meta Muse / xAI Grok / ChatGPT / DeepSeek / Copilot API proxy, async job runner, Claude Notes, local Files/Git, and zsh Terminal. |
| `index.html` | Unified dashboard shell (Apps + AI Dev Dashboard tabs + preview/settings modals). |
| `ai-os.css` / `ai-os.js` | Styling and client logic for the AI Dev Dashboard modules. |
| `open-ui.sh` | Opens the dashboard in kiosk mode in Chrome, Edge, Brave or Vivaldi (separate profile). Falls back to Safari full screen. |
| `Open Soda Desktop.command` | Reopens the dashboard after you quit it. |
| `Uninstall Soda Desktop.command` | Removes LaunchAgents and runtime files (keeps this folder and logs). |

## Setup Notes
- **Google AI (Gemini) / Meta Muse / xAI Grok / ChatGPT / DeepSeek / Copilot:** Click the `⚙` icon (or `⌘,`), paste your API key for any provider, and click **Verify & Load Models**. Keys are saved locally in `~/Library/Application Support/SodaDesktop/ai-os-config.json` with `0600` permissions and sent server-side via `curl --config -` on stdin (never exposed in browser DOM or `ps` argv).
- **Local vs Remote Ollama:** Defaults and model recommendations adapt automatically to this Mac's hardware (e.g., `qwen3.8:27b` on 32 GB Apple Silicon, or 1B–3B models on 8 GB Intel Macs). You can also point **Remote Ollama** at a separate Ubuntu/LAN box (`OLLAMA_HOST=0.0.0.0:11434 ollama serve`).

## Security
- Listens on loopback `127.0.0.1` only and rejects any non-loopback `Host` header (blocks DNS rebinding).
- Every app action and every AI/Ollama/Gemini/Meta/xAI/Hermes/Notes/Files/Shell/Settings/Jobs endpoint requires the random per-boot `X-SD-Token` header.
- File and shell access are enabled by default inside the token-protected local UI and can be restricted to specific workspace roots in Settings (`Allow full local machine access`).
- macOS privacy permissions (Documents, Full Disk Access, Automation) are respected as configured in System Settings.
- Generated HTML previews run inside `<iframe sandbox="allow-scripts">`.
- **What leaves this Mac.** Everything else stays local, and none of these send your files or notes unless you attach them to a chat.

  | Service | Address | When |
  |---|---|---|
  | Google AI (Gemini) | `generativelanguage.googleapis.com` | You chat or **Verify & Load Models** with Gemini. Sends the prompt, chat history and any attached notes or files, with your API key. |
  | Meta Muse | `api.meta.ai` | Same, when Meta Muse is the provider. |
  | xAI Grok | `api.x.ai` | Same, when xAI Grok is the provider. |
  | ChatGPT (OpenAI) | `api.openai.com` | Same, when ChatGPT is the provider. |
  | DeepSeek | `api.deepseek.com` | Same, when DeepSeek is the provider. |
  | Copilot | the endpoint you enter | Same, when Copilot is the provider. Nothing is sent until you set a URL. |
  | chatgpt.com / chat.deepseek.com / copilot.microsoft.com | your default browser | Only when you click that status-bar chip with no app installed and no key saved. Soda Desktop just opens the page. |
  | Remote Ollama | the URL you set | Chats and model actions with the Remote target. It is also polled **automatically** for status when the dashboard opens or the Ollama tab refreshes, whenever a Remote URL is saved. |
  | GitHub | `api.github.com` | **Check Update** in Ollama & Models or Hermes: asks for the latest release number. Only that request is sent (plus your IP address, as with any web request). |
  | Ollama | `ollama.com`, `github.com` | **Update Ollama**: downloads the new version. |
  | Nous Research | `hermes-agent.nousresearch.com`, `github.com` | **Install Hermes** runs its install script; **Update Hermes** runs `hermes update`. |
  | Hermes Agent | per `~/.hermes/config.yaml` | Once installed, the Hermes CLI and Gateway call whatever model providers you configure there. Soda Desktop doesn't control that traffic. |

## Notes
- "After boot" means after you log in, because LaunchAgents start at login. To launch straight from a cold boot, turn on automatic login in System Settings → Users & Groups. FileVault must be off for this.
- macOS shows a "Background Items Added" notice once. That's expected.
- Exit full screen: **⌘Q** in Chrome/Edge/Brave kiosk mode, **⌃⌘F** in Safari.
- Logs: `~/Library/Logs/SodaDesktop/`. Diagnostics: `perl launcher.pl --list`.

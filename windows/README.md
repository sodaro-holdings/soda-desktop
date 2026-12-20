# Soda Desktop for Windows

The Windows version of Soda Desktop: a full-screen launcher that shows every app in your Start menu with live status, plus a **Local AI** tab that manages Ollama on this PC.

It's built to be safe on a managed work laptop:
- **Nothing to install.** It runs on the Windows PowerShell 5.1 that comes with Windows. No admin rights needed.
- **Nothing leaves the PC.** There are no cloud AI providers. The only outside calls are the ones you click: **Check for update** (GitHub) and model downloads (ollama.com). The header link chips just open a web page in your browser; Soda Desktop sends nothing to it.
- **Files and Terminal stay in your work folders.** They open only the folders listed in `workspace.json`, which the window itself can't change.

## Install
1. Double-click **Install Soda Desktop.cmd**. It:
   - copies the app to `%LOCALAPPDATA%\SodaDesktop\app`, outside OneDrive so syncing can't interfere
   - checks the scripts for syntax errors
   - adds **Soda Desktop** to your Desktop and Start menu
   - asks whether to open it full screen each time you sign in
   - opens it
2. Edited a file in this folder? Run the installer again to apply it.

## Apps tab (Ctrl+1)
- **Every Start menu app**, grouped by type: AI, Security, Developer, Browsers, Communication, Productivity, Creative & Media, Utilities.
- **Live status every 3 seconds:**

  | Status | Meaning |
  |---|---|
  | Running | Has an open window |
  | Background only | Running with no window |
  | High CPU | 80% of a core or more |
  | High memory | 2 GB or more |
  | Not running | Not open |

  Running apps also show CPU, memory and process count.
- **Header:** CPU, memory, free disk, battery and uptime.
- **Each tile:** click to open. **Close** closes the app normally, so it can still ask you to save. **Show** opens its folder in File Explorer.
- **Command bar:** for example `open teams and outlook`, `close apps over 1 GB`, `what's using the most memory?`, `is zoom running?`, `show ai apps`, `rescan`. These are local rules; nothing is sent anywhere.
- **Bulk close** always asks first. It never closes the browser showing Soda Desktop, File Explorer or security tools.

## Local AI tab (Ctrl+2)
- **Status:** whether Ollama is installed and running, its version, and **Check for update**.
- **Models:** size, parameters, quantization and last update for each model.
  - **Update** downloads the newest version of a model.
  - **Delete** removes a model, after asking.
  - **Unload** frees a model from memory.
  - **Download** a new model by name.
- **Update Ollama & models...** opens **Update Local AI.cmd**, which asks before each change. You can also double-click that file yourself. It:
  1. installs or updates Ollama for your account only, using winget, or the signed installer from ollama.com if winget isn't available
  2. updates every installed model
  3. if you have no models, offers one sized for this PC's memory, using the same picks as the Mac profiles: `qwen3.5:4b` with 12 GB or more, otherwise `qwen2.5-coder:1.5b`

> **Work-laptop policy:** installing Ollama yourself may be against IT policy on a managed laptop. If Company Portal or Software Center offers it, use that. Soda Desktop works without Ollama; the Local AI tab just says it isn't installed.

## Hermes Agent and AI Studio
- **Configure Local AI.cmd** (also the **Configure local AI...** button on the Local AI tab) sets up Ollama and Hermes to work together. It asks before each change:
  1. finds Ollama and Hermes, wherever they were installed
  2. sets `OLLAMA_CONTEXT_LENGTH=65536` for your account and restarts Ollama. Hermes refuses to start with less than 64,000 tokens, and Ollama's default is 4,096.
  3. picks a model for this PC (`qwen3.5:4b`, or `qwen3.5:9b` with 28 GB or more), downloads it if needed and checks it loads with the full window
  4. backs up Hermes' `config.yaml`, then runs `hermes config set` for `model.provider custom`, `model.base_url http://127.0.0.1:11434/v1`, `model.default <model>` and `model.context_length 65536`
  5. asks Hermes a test question through Ollama
- **Local AI tab, Hermes panel:** version, config file, provider, endpoint, model, both context sizes and Gateway status. A warning lists anything not set up for local Ollama. Buttons: **Open Hermes chat**, **Start/Stop Gateway** (`127.0.0.1:8642`), **Update Hermes...** (`hermes update --check`, then asks), **hermes doctor**.
- **AI Studio tab (Ctrl+3):** chat with any installed Ollama model. Replies run in the background, so the rest of Soda Desktop stays responsive. The last 60 messages are kept in this window. Nothing leaves the PC.
- **Speed:** on a CPU-only laptop, expect a few tokens per second, and a minute or more for the first reply while the model loads.

## Claude Notes, Files and Terminal (Ctrl+4, Ctrl+5, Ctrl+6)
These three tabs can open only the **allowed folders** listed in `%LOCALAPPDATA%\SodaDesktop\workspace.json`.
- **Defaults:** your `claude` folder, OneDrive Documents, Documents, Downloads, and `source\repos` if it exists.
- **Changing them:** the window can show the list (**Files > Allowed folders...**) but can't change it. Edit the file in Notepad and save it; Soda Desktop picks it up straight away. Every path the window sends is checked against this list.

**Claude Notes**
- **What's listed:** the Markdown and text files in your `claude` folder, grouped by subfolder, newest first. Backup, `.git` and `node_modules` folders are skipped.
- **OneDrive:** online-only files show a **cloud** tag. Listing doesn't download them; opening one does.
- **Viewing and editing:** Markdown is shown formatted. **Edit** switches to the editor, and **Save** (Ctrl+S) keeps the file's encoding and line endings.
- **New note** creates a Markdown file in `claude\AI-Dev-OS-Notes`.
- **Send to AI Studio** puts the note, up to 20,000 characters, into an AI Studio message for you to finish.

**Files**
- **Browsing:** browse the allowed folders with clickable breadcrumbs. A **git: branch** badge shows inside repositories, read from `.git\HEAD`; Git doesn't need to be installed.
- **Editing:** open text files up to 2 MB and save them with Ctrl+S. Markdown has a **Preview** button. Binary files and files over 2 MB aren't opened.
- **Other actions:** **New file**, **New folder**, **Show in Explorer**, **Attach to AI**.
- **Safe saves:** if a file changed on disk since you opened it, Soda Desktop asks before overwriting it.

**Terminal**
- **How it runs:** each command runs in Windows PowerShell, in the background, starting in an allowed folder you pick. Output streams in as it runs. **Stop** ends the command and anything it started.
- **Limits:** commands that wait for input aren't supported and stop at the time limit (10 minutes; change it with `terminalTimeoutSec`). At most 3 commands run at once.
- **Shortcuts:** Up and Down recall history. `cls` clears the output. Quick buttons: `ollama list`, `ollama ps`, `hermes --version`, `hermes doctor` and more.
- **Caution:** a command runs as you and can reach anything your account can, not just the allowed folders. To turn the Terminal off, set `"terminal": false` in `workspace.json`.

## AI link chips (header)
- Small chips next to the clock open AI web pages in your **default browser** (where you're already signed in). Soda Desktop only opens the page; it sends no prompts, files or keys.
- The list is `"aiLinks"` in `workspace.json`. The default is **Copilot** (Microsoft 365 Copilot Chat). Click **+** to open the file in Notepad, edit it and save; the chips update within 30 seconds.
- Only `https://` addresses are accepted, up to 8, names up to 24 characters. The window can't change the list, and it can only open entries in it.
- Example:
  ```json
  "aiLinks": [
    { "name": "Copilot", "url": "https://m365.cloud.microsoft/chat" },
    { "name": "My AI tool", "url": "https://example.com/" }
  ]
  ```
- On a work laptop, list only the AI tools your company has approved.

## AI status row (next to the tabs)
- **Claude**, **Quick**, **Ollama** and **Hermes** show live status: running (green), stopped or needs setup (amber), or not found.
- **Claude** and **Quick** open or switch to the app from your Start menu. With no Quick app installed, **Quick** opens an `aiLinks` entry whose name contains "Quick", if you add one.
- **Ollama** and **Hermes** open the **Local AI** tab, where you can start, configure or update them.

## Theme
The button left of full screen cycles **Auto, Light, Dark**:
- the half-circle icon means **Auto**, which follows Windows' light/dark setting (Settings > Personalization > Colors) live
- the sun icon means **Light**
- the moon icon means **Dark**

## Files
| File | Purpose |
|---|---|
| `server.ps1` | Local service on `localhost:8787`. It reads the Start menu (`Get-StartApps` plus shortcuts), gets live status from `Win32_Process`, opens, closes and shows apps, and talks to Ollama. |
| `index.html` | The window: the Apps and Local AI tabs, plus the theme button. |
| `launch.ps1` | Starts the service if needed, then opens Edge or Chrome in app mode with its own profile. Full screen at sign-in, maximized otherwise. |
| `update-ai.ps1` / `Update Local AI.cmd` | Install or update Ollama and its models. |
| `workspace.ps1` | Claude Notes, Files and Terminal. Every path is checked against `workspace.json`. |
| `configure-ai.ps1` / `Configure Local AI.cmd` | Configure Ollama's context window, the model and Hermes Agent to work together. |
| `install.ps1` / `Install Soda Desktop.cmd` | Installer. |
| `uninstall.ps1` / `Uninstall Soda Desktop.cmd` | Removes the shortcuts and `%LOCALAPPDATA%\SodaDesktop`. Keeps this folder and Ollama. |
| `Open Soda Desktop.cmd` | Same as the Desktop icon. |

## Security
- **Local only:** listens on `localhost` and rejects other host names and non-local connections.
- **Per-run key:** every API call needs a random key that changes each time the service starts. POST requests must send it as a header from this page, so other websites can't trigger actions.
- **FIPS-safe:** uses only FIPS-compliant crypto classes, for laptops that enforce FIPS mode.
- **No secrets stored:** Soda Desktop keeps no API keys or passwords.

## Troubleshooting
| Problem | Fix |
|---|---|
| Nothing opens | See `%LOCALAPPDATA%\SodaDesktop\logs\server.log`. |
| "Scripts are disabled" / blocked | Group Policy enforces a PowerShell execution policy. The installer warns about this. Ask IT for an exception. |
| Edge asks you to sign in to a new profile | Your browser policy forces sign-in. In `launch.ps1`, set `$UseOwnProfile = $false`, then run the installer again. |
| Port 8787 in use | Another program is using it. Run `server.ps1 -Port 8788` and change `$Port` in `launch.ps1` to match. |
| An app shows "Not running" while it's open | Some apps start from a helper program, such as `Update.exe`. Soda Desktop can still open them, but can't always track their status. |

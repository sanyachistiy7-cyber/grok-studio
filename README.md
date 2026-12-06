# Grok Studio

A small Windows desktop shell for [Grok Build](https://github.com/xai-org/grok-build), written in PowerShell and WinForms. It does not replace the CLI, it makes it quicker to jump between projects and sessions.

- **Any folder:** pick it, type or paste a path, or drag a folder in. No `.grok` config needed in the project.
- **Project list:** favorites ★, recent ·, folders that already have Grok sessions ◦.
- **Open / New / Stop:** start Grok in a folder, create an empty project folder with a fresh session, stop the running one (one Grok at a time).
- **Continue, YOLO, model:** options passed to the CLI. A session can be resumed with a double click.
- **Embed:** run Grok inside the Studio window.
- **Shot (F8):** screenshot into `~/.grok/screenshots`.
- **Live Assist (F10):** a separate window with a live screen preview. Type a question, press Ctrl+Enter, and the current frame goes to Grok in a new headless session, without touching the session open in Studio.

New projects are created in `%USERPROFILE%\GrokProjects\<name>`.

## Requirements

- Windows 10/11 with Windows PowerShell 5.1
- Grok Build installed at `%USERPROFILE%\.grok\bin\grok.exe`

## Run

```powershell
powershell -ExecutionPolicy Bypass -File .\GrokStudio.ps1
```

Desktop and Start menu shortcuts that start it without a console window:

```powershell
.\Install-DesktopShortcut.ps1
```

## Keys

| Key | Action |
|-----|--------|
| Enter in the path box | remember the folder and open Grok |
| Enter | open Grok |
| Esc | stop |
| F5 | refresh lists |
| F8 | screenshot |
| F10 | Live Assist |
| Ctrl+L | focus the Grok pane |
| double click a session | resume it (`-r`) |

## Files

| File | What |
|------|------|
| `GrokStudio.ps1` | the Studio window |
| `GrokLiveAssist.ps1` | Live Assist |
| `GrokLauncher.ps1` | older launcher, kept as a fallback |
| `GrokOrbital.FX.ps1` | sound and particle effects for the older launcher |
| `Start-GrokLauncher.vbs` | silent start |
| `Install-DesktopShortcut.ps1` | shortcuts |

Settings are stored in `%USERPROFILE%\.grok\launcher.json`.

## License

MIT, see [LICENSE](LICENSE).

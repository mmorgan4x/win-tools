# win-tools

Small Windows helpers for the desk setup. Each runs at login from a Startup shortcut.

| Tool | What it does | Install |
|---|---|---|
| [logi-sync](logi-sync) | Logitech keyboard + mouse switch computers together on one Easy-Switch press. | `make-install-cmd.ps1` (also builds a one-line install for the other PC) |
| [monitor-switch](monitor-switch) | Page Up switches a shared monitor's input over DDC/CI; while it shows the other PC, this desktop moves windows off it, makes another screen primary, and parks it out of the cursor's reach. | `install.ps1 -SwitchArgs "1 0 18"` |
| [net-monitor](net-monitor) | Tray app (PowerShell 7 / .NET, C# in memory): pings every 15 s, logs outages with cause (Wi-Fi / router / ISP), popups on drop/return, speed test every 30 min. Left-click: status card with ping + speed charts. CSVs in `OneDrive\net-monitor`; `report.ps1 [-Days 7]` summarizes. | `pwsh -File NetMonitor.ps1 install` (`uninstall`, `quit`) |
| [move-to-mouse](move-to-mouse) | End key moves the active window to the monitor under the mouse (AutoHotkey v2). | Startup shortcut to `MoveToMouse.ahk` |

Smart App Control is on: self-built unsigned `.exe` files are blocked, so C# runs in memory via PowerShell `Add-Type`.

Each tool folder has its own README (usage, files, roadmap) or CLAUDE.md.

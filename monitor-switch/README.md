# monitor-switch

One monitor shared by two PCs. Page Up switches its input over DDC/CI, instantly. A watcher reads the input every second, so switches made from the other PC or the monitor's buttons count too:

- **Monitor shows the other PC:** its windows move to another screen, another screen becomes primary (taskbar, tray, notifications), and the monitor is parked at a corner of the desktop, touching it at one point, so the cursor can't cross onto it.
- **Monitor shows this PC again:** windows go back and the usual layout returns.

The monitor is never detached: Windows can't talk DDC/CI to a detached monitor, and a PC switching back would find no signal.

## Install

```
install.ps1 -SwitchArgs "1 0 18"
```

Arguments: position (1 = rightmost monitor that answers DDC/CI, used only for the first pick), fixed input for Page Up (0 = toggle 17/18), this PC's input (17 = HDMI1, 18 = HDMI2). Runs at login from a Startup shortcut, as hidden PowerShell loading `MonitorSwitch.cs` in memory (Smart App Control blocks self-built `.exe` files).

`monitor-switch.ps1 status` shows the monitor's input.

## Files (`%LOCALAPPDATA%\monitor-switch`)

- `monitor.txt`: the shared monitor's hardware ID, picked once by position. Delete it to pick again.
- `ours.txt`: this PC's input.
- `layout.txt`: the usual display positions, present only while the monitor is parked.
- `primary.txt`: which screen stays primary while parked, per set of screens. The current primary is kept; if the shared monitor was primary, the last one used for that set wins (change it while parked and it sticks), else the largest.
- `monitor-switch.log`: every press and change (rotates at 1 MB to `.old`).

## Roadmap

- Pick keys and screens without editing code: point-to-bind (mouse on a monitor + Ctrl+key binds that key to it, saved by hardware ID) or a tray menu. A settings file maps key, monitor, and this PC's input, so several shared monitors each get their own key.

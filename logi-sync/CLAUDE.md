# logi-sync: handoff context (built 2026-11-24/25 in one Claude Code session)

## Goal
- Matt wants keyboard + mouse to switch computers together with one press. Ideal: press mouse Easy-Switch button -> keyboard jumps too; press keyboard Easy-Switch key -> mouse jumps too. Instant, reliable, no screen-edge switching (rejected Logi Flow edge mode: "no edge screen madness").
- Match by computer, not channel number: devices may have different channel counts/orders (2 vs 3, 1,2,3 vs 1,3,2).

## Hardware / machines
- Mouse: Logitech M585 (BLE PID B01B, 2 channels, Easy-Switch button on top). Also Unifying capable, but used over Bluetooth.
- Keyboard: Logitech MX Mechanical (BLE PID B366, 3 Easy-Switch keys). Bolt capable, used over Bluetooth.
- Channel map (stored on devices, read via HID++ 0x1815): ch1 = personal PC, ch2 = second PC. Keyboard ch3 unpaired. (Host names, paths and BLE addresses: private notes.)
- Both Windows 11. Second PC: Windows PowerShell 5.1 + pwsh 7. Script folder: `$HOME\logi-sync` on both.
- A stale second M585 pairing exists on the second PC; the resolver skips it (not openable).

## What was ruled out (research, 2026-11-24)
- Logitech has no native "mouse button switches keyboard". Logitech docs: mouse Easy-Switch button only moves mouse.
- Enhanced Easy-Switch (Options+ 2.3+, Apr 2026): keyboard keys pull a linked mouse. Keyboard list officially MX Keys S / MX Keys Mini variants, but Matt's MX Mechanical Options+ Easy-Switch tab DOES show "Link compatible devices"; M585 not compatible ("No compatible devices found!": Unifying-era mouse). Needs Bolt mouse (MX Master 3S/4, MX Anywhere 3S, MX Ergo S). M650 = single host, unsuitable.
- MX Master 4 Actions Ring has "Easy-Switch 2 Devices". M585 in Options+ also has "Show Actions Ring" + Easy-Switch 2 Devices action; tried, Matt found it inconsistent (BLE reconnect flakiness).
- Alternatives listed: USB switch with desk remote + receivers (most reliable hardware), KVM, PowerToys Mouse Without Borders (hotkey, network), Deskflow/Synergy. Others built similar hacks (github slaycio/logitech-easyswitch-sync, pypi logitech-flow-kvm, omarshabab.com mac script).
- Generic Bluetooth keyboards can't do this: relies on Logitech HID++ CHANGE_HOST command.

## How it works (current design, v2)
- Files: `LogiSync.cs` (all logic, C# 5 so Windows PowerShell 5.1 Add-Type compiles it), `logi-sync.ps1` (launcher: resolve devices, run, restart loop), `make-install-cmd.ps1` (deploy helper), this file.
- Runs on EVERY computer (both PCs). Each instance only acts on devices currently connected to it.
- Presence: Windows devnode property DEVPKEY_Device_IsConnected {83da6326-97a6-4088-9453-a1923f573b29},15 on `BTHLE\DEV_<addr>` node, polled every 100 ms via cfgmgr32. No radio traffic (pinging would drain batteries).
- Commands: HID++ 2.0 long reports (20 bytes, report id 0x11, device index 0xFF for direct BLE) written to the HID collection with usage page FF43 usage 0202 (M585 = COL03 "Logitech Download Assistant", MX Mechanical = COL04). Works while Logi Options+ runs (shared handles).
  - root feature 0x0000 fn0 getFeature(id) -> index. On both devices CHANGE_HOST 0x1814 = idx 9, HOSTS_INFO 0x1815 = idx 10 (0x0A).
  - 0x1814 fn0 getHostInfo -> [count, current]; fn1 setCurrentHost(ch, 0-based) -> device jumps immediately, no reply.
  - 0x1815 fn1 getHostInfo(h) -> r[5]=status(1 paired), r[8]=name len; fn3 getHostFriendlyName(h, offset) -> 14 name bytes from r[6].
  - swId used 0x0A; notifications (swId 0) ignored.
- Names read ONCE at first connect (Init), then handle closed. Later only SwitchTo opens handle briefly. (Earlier version re-read names on every reconnect: ~12 requests during BLE reconnect caused "init failed no reply" + glitches.)
- Logic: departure-based. Device leaves this PC -> if it was just used, its destination = its only other paired computer -> send the other device to the channel with the same host name.
  - Mouse departure: other = keyboard. Guard: M585 used within MouseWindowSec (30 s).
  - Keyboard departure: other = mouse. Guard: keyboard typed within KeyWindowSec (60 s). Guards stop device sleep/disconnect from looking like a switch.
  - "Used" times from Raw Input per device (class LsRaw): hidden HWND_MESSAGE window, RegisterRawInputDevices keyboard+mouse with RIDEV_INPUTSINK, WM_INPUT header only (RID_HEADER), device name matched on "pid&b366"/"pid&b01b". No keystroke contents, no hooks (EDR-friendlier). Fallback if Raw Input fails: old heuristic (input without cursor move = typing).
  - Ignore departure of the device WE just sent (per-device `moved`, 5 s).
  - Connection blip guard: departure < 0.5 s after arrival ignored (seen: keyboard dropped 115 ms after arriving). Not 2 s: Matt toggles as fast as ~1.2 s.
  - Resend: if sent device still connected after 1 s, resend up to 4 tries total (fast typing made keyboard drop the command). Cancel if triggering device comes back.
  - Ambiguous destination (device has >1 other paired computer) -> ignore + log.
  - Pairing devnode gone 60 s (re-paired, new IDs) -> Run throws -> launcher logs + re-resolves.
- Launcher: single-instance mutex `Local\LogiSync`; waits until both devices resolvable; `while(true){try Run catch log; sleep 5}`.
- Auto-start: Startup folder shortcut `logi-sync.lnk` -> `powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "<folder>\logi-sync.ps1"` (both PCs).
- Log: `logi-sync.log` beside script, deleted at 1 MB. First line per start: `version vN`. Departures log "(last used X s ago)" / "(last typed X s ago)".

## Dead ends (don't retry)
- Diverting M585 Easy-Switch button (REPROG_CONTROLS_V4 0x1B04 setCidReporting CID 0x00D7, flags show divertable 0xA0): getCidReporting confirms diverted, but firmware switches host anyway and no event arrives. Unusable.
- MX Mechanical host keys CID 0x00D1-0x00D3 not divertable (flags 0x04).
- Get-FileHash fails in powershell.exe launched from pwsh 7 (inherited PSModulePath). Avoid module cmdlets beyond core; Get-PnpDevice works.
- PowerShell var `$pid` is reserved ($PID).

## Test status
- Verified: mouse button -> keyboard follows (~5 ms after mouse departure detected); keyboard key -> mouse follows; resend rescued dropped commands; blip guard fired correctly 00:42:55; Raw Input ages logged correctly (0.1-0.2 s mouse, 3.4 s typed); v2 no desyncs.
- Desyncs seen earlier and fixed: dropped command while typing fast (resend), reconnect blip (blip guard), restart during update (expected).
- NOT tested: 15+ min idle sleep (do devices disconnect when asleep?), auto-start after sign-in, laptop lid close/sleep within 30 s of mouse use, keyboard key after mouse-only use > 60 s (expected: ignored; loosen keyWindow if annoying), keyboard key 3 (unpaired) sends mouse to personal PC (known, rare).

## Deploy workflow
- Edit `LogiSync.cs` / `logi-sync.ps1`, then run `.\make-install-cmd.ps1` in this folder: bumps `// version: N` in LogiSync.cs, compile-checks under powershell.exe 5.1, restarts local copy, writes `install-cmd.txt` + clipboard.
- Paste install command in PowerShell on the OTHER PC (clipboard does not cross machines; Matt emails/messages it to himself). It stops old copy, unzips (base64 embedded) to `$HOME\logi-sync`, sets Startup shortcut, starts hidden, prints `logi-sync vN`. Both PCs should show same vN.
- Check other PC log: `gc $HOME\logi-sync\logi-sync.log -Tail 30` (keep commands one line; long pasted commands wrap and break).

## Ideas discussed, not started
- 3+ computers: mouse with single cycling button -> assume next paired channel; keyboard with per-host keys needs LAN peer messaging (arrival PC tells others). VPN may block LAN.
- Mac: needs separate port (IOKit HID / hidapi); HID++ commands same.
- Publish: C# .NET 8 single-file tray app (NotifyIcon: device status, on/off, start at login, open log, failure toast), auto-detect any Logitech HID++ device with 0x1814 instead of hard-coded PIDs, Bolt/Unifying receiver support (device index 1-6 instead of 0xFF), GitHub personal repo MIT + Releases, later winget; unsigned exe -> SmartScreen warning; no "Logitech"/"Logi" in product name. Matt said "no" to starting this for now.

## Matt preferences
- Terse replies, plain words. Don't click his desktop unless he says he won't touch the mouse until "done".

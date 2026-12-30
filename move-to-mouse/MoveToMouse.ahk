; End key: move the active window to the monitor under the mouse cursor.
; Uses Windows' own Win+Shift+Left/Right move, so size, DPI scaling and maximized state are handled natively.
; Started at login via Startup shortcut. Edit the hotkey below, then double-click this file to reload.
#Requires AutoHotkey v2.0
#SingleInstance Force

End:: {
    DllCall("SetThreadDpiAwarenessContext", "ptr", -4, "ptr")
    hwnd := WinExist("A")
    if !hwnd
        return
    cls := WinGetClass(hwnd)
    if (cls = "Progman" || cls = "WorkerW" || cls = "Shell_TrayWnd")
        return
    CoordMode "Mouse", "Screen"
    MouseGetPos &mx, &my
    dst := DllCall("MonitorFromPoint", "int64", (my << 32) | (mx & 0xFFFFFFFF), "uint", 2, "ptr")
    src := DllCall("MonitorFromWindow", "ptr", hwnd, "uint", 2, "ptr")
    if (dst = src)
        return
    key := Center(dst) < Center(src) ? "{Left}" : "{Right}"
    cur := src
    Loop MonitorGetCount() {
        prev := cur
        Send "#+" key
        ; wait (up to 300ms) for the window to actually land on the next monitor
        start := A_TickCount
        while ((cur := DllCall("MonitorFromWindow", "ptr", hwnd, "uint", 2, "ptr")) = prev && A_TickCount - start < 300)
            Sleep 10
        if (cur = dst || cur = prev)
            break
    }
}

Center(mon) {
    mi := Buffer(40, 0)
    NumPut "uint", 40, mi
    DllCall("GetMonitorInfo", "ptr", mon, "ptr", mi)
    return (NumGet(mi, 4, "int") + NumGet(mi, 12, "int")) / 2
}

# Runs MonitorSwitch now and at every login (hidden PowerShell loading MonitorSwitch.cs in memory).
# -SwitchArgs: "<position> [fixed input or 0 to toggle] [this PC's input]", e.g. "1 0 17" toggles, this PC on HDMI1.
param([string]$SwitchArgs = "1")
$ps1 = "$PSScriptRoot\monitor-switch.ps1"
# Stop the running copy.
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -match 'monitor-switch\.ps1' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
$s = (New-Object -ComObject WScript.Shell).CreateShortcut("$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup\MonitorSwitch.lnk")
$s.TargetPath = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$s.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ps1`" $SwitchArgs"; $s.WindowStyle = 7; $s.Save()
Start-Process $s.TargetPath -ArgumentList $s.Arguments -WindowStyle Hidden
"MonitorSwitch running with args: $SwitchArgs"

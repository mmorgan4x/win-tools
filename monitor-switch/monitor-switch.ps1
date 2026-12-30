# Page Up switches a shared monitor's input via DDC/CI; a watcher hides it from this PC's desktop while it shows the other PC. Runs at login via install.ps1.
# Args: [position: 1 = rightmost DDC monitor] [input to always set, 0 = toggle 17/18] [this PC's input], or "status".
param([string]$Position = "1", [int]$FixedInput = 0, [int]$Ours = 0)
Add-Type -TypeDefinition (Get-Content (Join-Path $PSScriptRoot 'MonitorSwitch.cs') -Raw)
$a = @("$Position"); if ($Position -ne "status") { $a += "$FixedInput"; $a += "$Ours" }
exit [MonitorSwitch]::Main($a)

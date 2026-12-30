# Run on every computer: powershell -NoProfile -ExecutionPolicy Bypass -File logi-sync.ps1
# Log: logi-sync.log next to this file. PIDs: M585 = B01B, MX Mechanical = B366.
param([string]$MousePid = 'B01B', [string]$KeyboardPid = 'B366', [int]$KeyWindowSec = 60, [int]$MouseWindowSec = 30)
$ErrorActionPreference = 'Stop'

$mutex = New-Object System.Threading.Mutex($false, 'Local\LogiSync')
if (-not $mutex.WaitOne(0)) { 'already running'; exit 0 }

Add-Type -TypeDefinition (Get-Content (Join-Path $PSScriptRoot 'LogiSync.cs') -Raw)

function Resolve-Dev([string]$label, [string]$devPid) {
  $all = Get-PnpDevice | Where-Object { $_.InstanceId -match "^HID\\.*VID&02046D_PID&$devPid" }
  $hid = $all | Where-Object { [LsDev]::IsHidpp($_.InstanceId) } | Select-Object -First 1
  if (-not $hid) { return $null }
  $addr = ([regex]'_PID&\w{4}_REV&\w{4}_(\w{12})').Match($hid.InstanceId).Groups[1].Value
  $bt = Get-PnpDevice | Where-Object { $_.InstanceId -match "^BTHLE\\DEV_$addr\\" } | Select-Object -First 1
  if (-not $bt) { return $null }
  $d = New-Object LsDev; $d.Label = $label; $d.HidId = $hid.InstanceId; $d.BtId = $bt.InstanceId
  $d
}

$log = Join-Path $PSScriptRoot 'logi-sync.log'
# Same code on every computer = same version string.
$ver = 'v' + ([regex]'// version: (\d+)').Match((Get-Content (Join-Path $PSScriptRoot 'LogiSync.cs') -Raw)).Groups[1].Value
Add-Content $log "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') version $ver"
# Anything that stops Run (crash, re-paired device) gets logged, then devices are looked up again.
while ($true) {
  try {
    # HID collections only open while the device is connected here, so wait for both to show up once.
    while (-not ($m = Resolve-Dev 'mouse' $MousePid) -or -not ($k = Resolve-Dev 'keyboard' $KeyboardPid)) { Start-Sleep -Seconds 5 }
    [LogiSync]::Run($m, $k, $log, $KeyWindowSec, $MouseWindowSec)
  } catch {
    Add-Content $log "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') error: $($_.Exception.GetBaseException().Message), restarting in 5s"
  }
  Start-Sleep -Seconds 5
}

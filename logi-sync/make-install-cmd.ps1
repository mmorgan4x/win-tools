# Bump version, compile-check, restart local copy, build one-line install command for the other PC
# (install-cmd.txt + clipboard). Run from this folder in pwsh or Windows PowerShell.
$src = $PSScriptRoot
$cs = Join-Path $src 'LogiSync.cs'; $text = Get-Content $cs -Raw
$n = [int]([regex]'// version: (\d+)').Match($text).Groups[1].Value + 1
[IO.File]::WriteAllText($cs, ([regex]'// version: \d+').Replace($text, "// version: $n", 1)); "building v$n"

powershell.exe -NoProfile -Command "Add-Type -TypeDefinition (Get-Content '$cs' -Raw)"; if ($LASTEXITCODE -ne 0) { 'compile failed'; exit 1 }

Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -match 'logi-sync\.ps1' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Start-Process powershell.exe -ArgumentList "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$src\logi-sync.ps1`"" -WindowStyle Hidden
'local copy restarted'

$zip = Join-Path $env:TEMP 'logi-sync.zip'; Remove-Item $zip -ErrorAction SilentlyContinue
Compress-Archive -Path (Join-Path $src 'LogiSync.cs'), (Join-Path $src 'logi-sync.ps1'), (Join-Path $src 'make-install-cmd.ps1'), (Join-Path $src 'CLAUDE.md') -DestinationPath $zip
$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($zip))
$cmd = @"
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -match 'logi-sync\.ps1' | ForEach-Object { Stop-Process -Id `$_.ProcessId -Force }; `$d="`$HOME\logi-sync"; New-Item -ItemType Directory -Force `$d | Out-Null; [IO.File]::WriteAllBytes("`$env:TEMP\ls.zip", [Convert]::FromBase64String('$b64')); Expand-Archive -Force "`$env:TEMP\ls.zip" `$d; `$s=(New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path ([Environment]::GetFolderPath('Startup')) 'logi-sync.lnk')); `$s.TargetPath="`$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"; `$s.Arguments="-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ``"`$d\logi-sync.ps1``""; `$s.WindowStyle=7; `$s.Save(); Start-Process `$s.TargetPath -ArgumentList `$s.Arguments -WindowStyle Hidden; 'logi-sync v' + ([regex]'// version: (\d+)').Match((Get-Content "`$d\LogiSync.cs" -Raw)).Groups[1].Value
"@
Set-Content (Join-Path $src 'install-cmd.txt') $cmd -NoNewline; Set-Clipboard $cmd
"install command for v$n on clipboard and in install-cmd.txt"

# Summary of the last -Days: outages and speed per day.
param([int]$Days = 7, [string]$DataDir = "$env:OneDrive\net-monitor")
$since = (Get-Date).AddDays(-$Days)
$out = @(Import-Csv "$DataDir\outages.csv" | Where-Object { [datetime]$_.start -ge $since })
$spd = @(Import-Csv "$DataDir\speed.csv" | Where-Object { [datetime]$_.time -ge $since -and $_.down_mbps })
"== Outages, last $Days days: $($out.Count), total $([math]::Round(($out | Measure-Object seconds -Sum).Sum / 60, 1)) min"
$out | Select-Object start, end, @{n='min'; e={[math]::Round($_.seconds / 60, 1)}}, cause | Format-Table -AutoSize | Out-String -Width 200
"== Speed per day (Mbps)"
$spd | Group-Object { ([datetime]$_.time).ToString('yyyy-MM-dd ddd') } | ForEach-Object {
    $d = $_.Group | ForEach-Object { [double]$_.down_mbps }; $u = $_.Group | Where-Object up_mbps | ForEach-Object { [double]$_.up_mbps }
    [pscustomobject]@{ day = $_.Name; tests = $_.Count
        down_avg = [math]::Round(($d | Measure-Object -Average).Average, 1); down_min = ($d | Measure-Object -Minimum).Minimum; down_max = ($d | Measure-Object -Maximum).Maximum
        up_avg = [math]::Round(($u | Measure-Object -Average).Average, 1) }
} | Format-Table -AutoSize | Out-String -Width 200
"== Last 5 tests"
Import-Csv "$DataDir\speed.csv" | Select-Object -Last 5 | Format-Table -AutoSize | Out-String -Width 200

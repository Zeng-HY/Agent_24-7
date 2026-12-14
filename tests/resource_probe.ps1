param(
    [ValidateRange(1, 86400)][int]$Seconds = 600,
    [Parameter(Mandatory)][string]$Out
)
$ErrorActionPreference = 'Stop'
function Get-Sample {
    $rows = @(Get-CimInstance Win32_Process)
    $byId = @{}
    foreach ($row in $rows) { $byId[[int]$row.ProcessId] = $row }
    $records = @{}
    foreach ($row in $rows) {
        if ($row.Name -notmatch '^(AgentRemote|pythonw?|msedgewebview2)\.exe$') { continue }
        $role = $null
        $group = $null
        $folder = $null
        $node = $row
        while ($node) {
            if ($node.Name -eq 'msedgewebview2.exe' -and $node.CommandLine -notmatch '--type=') {
                $group = $node.ProcessId
                if ($node.CommandLine -match '--user-data-dir=(?:"([^"]+)"|([^\s]+))') {
                    $folder = ($Matches[1] + $Matches[2])
                }
            }
            if ($node.Name -match '^(AgentRemote|pythonw?)\.exe$' -and $node.CommandLine -match 'AgentRemote') {
                if ($row.ProcessId -eq $node.ProcessId) {
                    $role = if ($node.CommandLine -match '--serve\b') { 'serve' } else { 'tray' }
                } elseif ($row.Name -eq 'msedgewebview2.exe') { $role = 'webview' }
                break
            }
            $parent = $byId[[int]$node.ParentProcessId]
            if (!$node.ParentProcessId -or !$parent -or $parent.CreationDate -gt $node.CreationDate) { break }
            $node = $parent
        }
        if (!$role) { continue }
        $proc = Get-Process -Id $row.ProcessId -ErrorAction SilentlyContinue
        if (!$proc) { continue }
        $records[[int]$row.ProcessId] = [pscustomobject]@{
            role=$role; group=$group; folder=$folder; born=$row.CreationDate
            cpu=$proc.TotalProcessorTime.TotalSeconds; read=[decimal]$row.ReadTransferCount
            private=$proc.PrivateMemorySize64; working=$proc.WorkingSet64; id=$row.ProcessId
        }
    }
    return $records
}
$started = Get-Date
$first = Get-Sample
$clock = [Diagnostics.Stopwatch]::StartNew()
Start-Sleep -Seconds $Seconds
$last = Get-Sample
$elapsed = $clock.Elapsed.TotalSeconds
$result = [ordered]@{ seconds=$Seconds; started=$started.ToString('o'); serve=$null; tray=$null; webview_groups=@(); webview_total_private_mb=0; all_total_private_mb=0 }
$groups = @{}
foreach ($row in $last.Values) {
    $old = $first[[int]$row.id]
    $metrics = [ordered]@{ pid=$row.id; cpu_percent=$null; read_bytes_per_minute=$null; working_mb=[math]::Round($row.working/1MB,2); private_mb=[math]::Round($row.private/1MB,2) }
    if ($old -and $old.born -eq $row.born) {
        $metrics.cpu_percent = [math]::Round(100*($row.cpu-$old.cpu)/$elapsed,2)
        $metrics.read_bytes_per_minute = [math]::Round(60*($row.read-$old.read)/$elapsed)
    }
    $result.all_total_private_mb += $row.private
    if ($row.role -ne 'webview') { $result[$row.role]=$metrics; continue }
    $result.webview_total_private_mb += $row.private
    if (!$row.group) { continue }
    if (!$groups.ContainsKey($row.group)) {
        $groups[$row.group] = [ordered]@{ user_data_dir=$row.folder; processes=0; private_mb=0; members=@() }
    }
    $g = $groups[$row.group]
    $g.processes++
    $g.private_mb += $row.private
    $g.members += $metrics
}
foreach ($g in $groups.Values) { $g.private_mb = [math]::Round($g.private_mb / 1MB, 2) }
$result.all_total_private_mb = [math]::Round($result.all_total_private_mb / 1MB, 2)
$result.webview_total_private_mb = [math]::Round($result.webview_total_private_mb / 1MB, 2)
$result.webview_groups = @($groups.Values)
$result | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $Out -Encoding utf8

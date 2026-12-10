#Requires -Version 5.1
<#
.SYNOPSIS
    PNWC SystemTester Recovery Edition: local deployment/recovery inventory.
.DESCRIPTION
    Queries available read-only providers. It never runs the full Windows
    diagnostic suite, benchmarks, scans for malware, downloads tools, unlocks
    volumes or changes disk/partition state. Missing providers are explicit.
    Reports are written only to the supplied existing directory.
#>
[CmdletBinding()]
param(
    [string]$ReportDir,
    [ValidatePattern('^[A-Za-z]:$')][string]$OfflineDrive,
    [ValidateRange(1,500)][int]$MaxEvents = 50,
    [ValidateRange(1,1000)][int]$MaxDriverFiles = 250,
    [ValidateRange(1,500)][int]$MaxCrashFiles = 50,
    [ValidateRange(1,5000)][int]$MaxEfsEntries = 250,
    [string]$CaseRoot,
    [string]$CaseId
)

$ErrorActionPreference = 'Stop'
$results = New-Object 'System.Collections.Generic.List[object]'
$case = $null

function Add-Inventory {
    param([string]$Name, [scriptblock]$Query, [switch]$EmptyIsValid)
    try {
        $items = @(& $Query)
        $status = if ($items.Count -eq 0) { if ($EmptyIsValid) { 'NoItems' } else { 'Unavailable' } } else { 'Collected' }
        $results.Add([pscustomobject]@{ Name = $Name; Status = $status; Data = $items; Error = $null })
    } catch {
        $results.Add([pscustomobject]@{ Name = $Name; Status = 'Unavailable'; Data = @(); Error = $_.Exception.Message })
    }
}

function Get-ObservedItem {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $current = $item
    while ($current) {
        if ($current.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Redirected offline path refused: $($current.FullName)"
        }
        if ($current.PSIsContainer) { $current = $current.Parent }
        else { $current = $current.Directory }
    }
    $item
}

function Write-NewReport {
    param([string]$Path, [string]$Text)
    $stream = [IO.File]::Open($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $writer = New-Object IO.StreamWriter($stream, (New-Object Text.UTF8Encoding($false)))
        try { $writer.Write($Text) } finally { $writer.Dispose() }
    } finally { $stream.Dispose() }
}

function Add-OfflineEvidence {
    param([string]$Name, [object]$Evidence)
    $Evidence | Add-Member -NotePropertyName Name -NotePropertyValue $Name
    $results.Add($Evidence)
}

try {
    if ([bool]$CaseRoot -ne [bool]$CaseId) { throw 'Supply CaseRoot and CaseId together.' }
    if ($OfflineDrive -and ($OfflineDrive -eq $env:SystemDrive -or $OfflineDrive -eq 'X:')) { throw 'Select an offline Windows drive, not the running system or PE RAM drive.' }
    if ($CaseRoot) {
        # Validate source/output separation before creating any case artefacts.
        $caseParent = [IO.Path]::GetFullPath($CaseRoot)
        if ($OfflineDrive -and [IO.Path]::GetPathRoot($caseParent).TrimEnd('\') -eq $OfflineDrive) { throw 'CaseRoot must not be on the selected offline drive.' }
        if ($ReportDir) { throw 'Use either ReportDir or CaseRoot/CaseId for recovery reports.' }
        Import-Module (Join-Path $PSScriptRoot 'toolkit\PNWC.Toolkit.psm1') -Force -ErrorAction Stop
        $case = Initialize-PnwcCase -CaseRoot $CaseRoot -CaseId $CaseId
        $ReportDir = $case.ReportsDirectory
    }
    if (-not $ReportDir) { throw 'Supply an existing ReportDir or CaseRoot/CaseId.' }
    Import-Module (Join-Path $PSScriptRoot 'SystemTester-Offline.psm1') -Force -ErrorAction Stop
    $dir = Get-Item -LiteralPath $ReportDir -Force -ErrorAction Stop
    if ($dir.PSProvider.Name -ne 'FileSystem' -or -not $dir.PSIsContainer) {
        throw 'ReportDir must be an existing filesystem directory selected for reports.'
    }
    # Refuse redirected report paths, including existing ancestor junctions.
    for ($parent = $dir; $null -ne $parent; $parent = $parent.Parent) {
        if (($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Report path contains a reparse point: $($parent.FullName)"
        }
    }
    if ($OfflineDrive) {
        if ($OfflineDrive -eq $env:SystemDrive -or $OfflineDrive -eq 'X:') {
            throw 'Select an offline Windows drive, not the running system or PE RAM drive.'
        }
        if ([IO.Path]::GetPathRoot($dir.FullName).TrimEnd('\') -eq $OfflineDrive) {
            throw 'Reports must not be written to the selected offline drive.'
        }
    }
    $pe = Test-Path -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\MiniNT'
    Add-Inventory 'System' { Get-CimInstance Win32_ComputerSystem -ErrorAction Stop | Select-Object Manufacturer,Model,TotalPhysicalMemory }
    Add-Inventory 'Firmware' { Get-CimInstance Win32_BIOS -ErrorAction Stop | Select-Object Manufacturer,SMBIOSBIOSVersion }
    Add-Inventory 'Processor' { Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object Name,Architecture,NumberOfCores,NumberOfLogicalProcessors }
    Add-Inventory 'Visible disks' { Get-Disk -ErrorAction Stop | Select-Object Number,FriendlyName,BusType,PartitionStyle,Size,OperationalStatus,IsOffline,IsReadOnly }
    Add-Inventory 'Visible partitions' { Get-Partition -ErrorAction Stop | Select-Object DiskNumber,PartitionNumber,DriveLetter,Type,Size,IsReadOnly,IsOffline }
    Add-Inventory 'Visible volumes' { Get-Volume -ErrorAction Stop | Select-Object DriveLetter,FileSystem,DriveType,Size,SizeRemaining,HealthStatus }
    Add-Inventory 'PE network adapters' { Get-CimInstance Win32_NetworkAdapter -Filter 'PhysicalAdapter=True' -ErrorAction Stop | Select-Object Name,NetEnabled,NetConnectionStatus }
    Add-Inventory -EmptyIsValid 'PE device problem codes' { Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -ErrorAction Stop | Select-Object Name,PNPClass,ConfigManagerErrorCode }

    if ($OfflineDrive) {
        $windows = Join-Path ($OfflineDrive + '\') 'Windows'
        Add-OfflineEvidence 'Offline BitLocker status' (Get-PnwcBitLockerEvidence -DriveLetter $OfflineDrive)
        Add-OfflineEvidence 'Offline Windows installation candidate' (Get-PnwcWindowsEvidence -WindowsPath $windows)
        Add-Inventory 'Offline complete crash dump metadata' {
            $dump = Join-Path $windows 'MEMORY.DMP'
            if (Test-Path -LiteralPath $dump -ErrorAction Stop) {
                $dumpItem = Get-ObservedItem $dump
                if ($dumpItem.PSIsContainer) { throw 'MEMORY.DMP is a directory, not an observed dump file.' }
                $dumpItem | Select-Object Name,Length,LastWriteTimeUtc
            } else { [pscustomobject]@{ Name = 'MEMORY.DMP'; Observation = 'Not visible; absence not verified' } }
        }
        Add-OfflineEvidence 'Offline minidump metadata' (Get-PnwcDirectoryEvidence -Path (Join-Path $windows 'Minidump') -Filter '*.dmp' -Limit $MaxCrashFiles)
        Add-OfflineEvidence 'Offline crash dump bug check headers' (Get-PnwcCrashDumpEvidence -WindowsPath $windows -Limit $MaxCrashFiles)
        Add-OfflineEvidence 'Offline shutdown, bug check and storage events' (Get-PnwcCrashStorageEventEvidence -Path (Join-Path $windows 'System32\winevt\Logs\System.evtx') -Limit $MaxEvents)
        Add-OfflineEvidence 'Offline Startup Repair log tail' (Get-PnwcTextTailEvidence -Path (Join-Path $windows 'System32\LogFiles\Srt\SrtTrail.txt'))
        Add-OfflineEvidence 'Offline servicing markers' (Get-PnwcServicingEvidence -WindowsPath $windows)
        Add-OfflineEvidence 'Offline OEM INF metadata' (Get-PnwcDirectoryEvidence -Path (Join-Path $windows 'INF') -Filter 'oem*.inf' -Limit $MaxDriverFiles)
        Add-OfflineEvidence 'Offline EFS attribute sample' (Get-PnwcEfsEvidence -Path (Join-Path ($OfflineDrive + '\') 'Users') -Limit $MaxEfsEntries)
        foreach ($log in @('System','Application')) {
            Add-OfflineEvidence "Offline $log events" (Get-PnwcEventEvidence -Path (Join-Path $windows "System32\winevt\Logs\$log.evtx") -Limit $MaxEvents)
        }
    }

    $runId = [guid]::NewGuid().ToString('N')
    $runUtc = [DateTime]::UtcNow.ToString('o')
    $report = [pscustomobject]@{
        SchemaVersion = 1
        RunId = $runId
        CollectedUtc = $runUtc
        OfflineDrive = $OfflineDrive
        Environment = $(if ($pe) { 'WinPE' } else { 'Full Windows / unconfirmed PE' })
        Scope = 'Recovery/deployment inventory; selected offline observations are limited and do not establish health, driver load state, crash root cause or malware clearance.'
        Checks = $results.ToArray()
    }
    $base = Join-Path $dir.FullName ("SystemTester-Recovery-{0}-{1}" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $runId)
    $ledger = @($results | ForEach-Object {
        [pscustomobject]@{
            SchemaVersion = 1; RunId = $runId; RecordedUtc = $runUtc
            Tool = 'SystemTester-Recovery'; Description = $_.Name; Status = $_.Status
            DurationMs = $null; NativeExitCode = $null
        }
    })
    Write-NewReport "$base.json" ($report | ConvertTo-Json -Depth 8)
    Write-NewReport "$base.csv" (($ledger | ConvertTo-Csv -NoTypeInformation) -join [Environment]::NewLine)
    $htmlRows = $results | Select-Object Name,Status,Error | ConvertTo-Html -Fragment
    $html = ConvertTo-Html -Title 'PNWC SystemTester Recovery' -Head '<style>body{font:15px Arial;margin:32px;color:#162b40}table{border-collapse:collapse}td,th{padding:8px;border:1px solid #ccc}th{background:#e3eef5}</style>' -Body (@('<h1>Pacific Northwest Computers | Recovery inventory</h1>','<p>Not a health or malware clearance. See JSON for observed data.</p>',"<p>Run: $runId | UTC: $runUtc</p>") + $htmlRows)
    Write-NewReport "$base.html" ($html -join [Environment]::NewLine)
    $nativeExitCode = if ($results.Where({ $_.Status -in @('Unavailable','Partial') }).Count) { 2 } else { 0 }
    if ($case) {
        $status = if ($nativeExitCode -eq 2) { 'Partial' } else { 'Succeeded' }
        $artifacts = @('.json','.csv','.html' | ForEach-Object { 'reports/' + [IO.Path]::GetFileName($base + $_) })
        Write-PnwcStageResult -CaseDirectory $case.CaseDirectory -Tool 'SystemTester-Recovery' -ToolVersion '1.2.0' -Status $status -Summary 'Read-only recovery inventory; bounded offline evidence, not a health clearance.' -Artifacts $artifacts -Details $report -NativeExitCode $nativeExitCode | Out-Null
    }
    Write-Host "Report bundle: $base (.json, .csv, .html)"
    $results | Select-Object Name,Status,Error | Format-Table -Wrap -AutoSize | Out-Host
    Write-Host 'Review unavailable checks; this is not a hardware health or malware clearance.'
    exit $nativeExitCode
} catch {
    $failureMessage = $_.Exception.Message
    if ($case) {
        try {
            Write-PnwcStageResult -CaseDirectory $case.CaseDirectory -Tool 'SystemTester-Recovery' -ToolVersion '1.2.0' -Status Failed -Summary 'Recovery inventory did not complete; retained reports may be incomplete.' -Details @{ Error = $failureMessage } -NativeExitCode 1 | Out-Null
        } catch { Write-Warning ('Failed to record case failure: ' + $_.Exception.Message) }
    }
    Write-Error -Message ("Recovery inventory failed: " + $failureMessage) -ErrorAction Continue
    exit 1
}

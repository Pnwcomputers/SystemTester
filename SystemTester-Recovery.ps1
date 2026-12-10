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
    [Parameter(Mandatory)][string]$ReportDir,
    [ValidatePattern('^[A-Za-z]:$')][string]$OfflineDrive,
    [ValidateRange(1,500)][int]$MaxEvents = 50
)

$ErrorActionPreference = 'Stop'
$results = New-Object 'System.Collections.Generic.List[object]'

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

try {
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
        Add-Inventory 'Offline BitLocker status' {
            $volume = Get-CimInstance -Namespace 'root\CIMV2\Security\MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -Filter "DriveLetter='$OfflineDrive'" -ErrorAction Stop
            $volume | Select-Object DriveLetter,ProtectionStatus,ConversionStatus
        }
        Add-Inventory 'Offline Windows installation candidate' {
            $kernel = Get-ObservedItem (Join-Path $windows 'System32\ntoskrnl.exe')
            $hive = Get-ObservedItem (Join-Path $windows 'System32\config\SYSTEM')
            [pscustomobject]@{ Root = $windows; KernelVersion = $kernel.VersionInfo.FileVersion; SystemHivePresent = (-not $hive.PSIsContainer) }
        }
        Add-Inventory 'Offline crash dump metadata' {
            $dump = Join-Path $windows 'MEMORY.DMP'
            if (Test-Path -LiteralPath $dump -ErrorAction Stop) {
                Get-ObservedItem $dump | Select-Object Name,Length,LastWriteTimeUtc
            } else { [pscustomobject]@{ Name = 'MEMORY.DMP'; Observation = 'Not visible; absence not verified' } }
            $mini = Get-ObservedItem (Join-Path $windows 'Minidump')
            Get-ChildItem -LiteralPath $mini.FullName -File -Filter '*.dmp' -Force -ErrorAction Stop |
                Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
                Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 50 Name,Length,LastWriteTimeUtc
        }
        Add-Inventory -EmptyIsValid 'Offline INF inventory (up to 250)' {
            $inf = Get-ObservedItem (Join-Path $windows 'INF')
            Get-ChildItem -LiteralPath $inf.FullName -Filter 'oem*.inf' -File -Force -ErrorAction Stop |
                Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
                Select-Object -First 250 Name,Length,LastWriteTimeUtc
        }
        foreach ($log in @('System','Application')) {
            Add-Inventory "Offline $log events (up to $MaxEvents)" {
                $evtx = Get-ObservedItem (Join-Path $windows "System32\winevt\Logs\$log.evtx")
                Get-WinEvent -Path $evtx.FullName -MaxEvents $MaxEvents -ErrorAction Stop |
                    Select-Object TimeCreated,Id,Level,ProviderName,RecordId
            }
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
        Scope = 'Recovery/deployment inventory; selected offline observations are limited and do not establish health, driver load state or malware clearance.'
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
    Write-Host "Report bundle: $base (.json, .csv, .html)"
    $results | Select-Object Name,Status,Error | Format-Table -Wrap -AutoSize | Out-Host
    Write-Host 'Review unavailable checks; this is not a hardware health or malware clearance.'
    if ($results.Where({ $_.Status -eq 'Unavailable' }).Count -gt 0) { exit 2 }
    exit 0
} catch {
    Write-Error -Message ("Recovery inventory failed: " + $_.Exception.Message) -ErrorAction Continue
    exit 1
}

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
param([Parameter(Mandatory)][string]$ReportDir)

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
    $pe = Test-Path -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\MiniNT'
    Add-Inventory 'System' { Get-CimInstance Win32_ComputerSystem -ErrorAction Stop | Select-Object Manufacturer,Model,TotalPhysicalMemory }
    Add-Inventory 'Firmware' { Get-CimInstance Win32_BIOS -ErrorAction Stop | Select-Object Manufacturer,SMBIOSBIOSVersion }
    Add-Inventory 'Processor' { Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object Name,Architecture,NumberOfCores,NumberOfLogicalProcessors }
    Add-Inventory 'Visible disks' { Get-Disk -ErrorAction Stop | Select-Object Number,FriendlyName,BusType,PartitionStyle,Size,OperationalStatus,IsOffline,IsReadOnly }
    Add-Inventory 'Visible partitions' { Get-Partition -ErrorAction Stop | Select-Object DiskNumber,PartitionNumber,DriveLetter,Type,Size,IsReadOnly,IsOffline }
    Add-Inventory 'Visible volumes' { Get-Volume -ErrorAction Stop | Select-Object DriveLetter,FileSystem,DriveType,Size,SizeRemaining,HealthStatus }
    Add-Inventory 'PE network adapters' { Get-CimInstance Win32_NetworkAdapter -Filter 'PhysicalAdapter=True' -ErrorAction Stop | Select-Object Name,NetEnabled,NetConnectionStatus }
    Add-Inventory -EmptyIsValid 'PE device problem codes' { Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -ErrorAction Stop | Select-Object Name,PNPClass,ConfigManagerErrorCode }

    $report = [pscustomobject]@{
        SchemaVersion = 1
        CollectedUtc = [DateTime]::UtcNow.ToString('o')
        Environment = $(if ($pe) { 'WinPE' } else { 'Full Windows / unconfirmed PE' })
        Scope = 'Recovery/deployment inventory of the running environment; no health verdict, no offline OS malware assessment.'
        Checks = $results.ToArray()
    }
    $name = 'SystemTester-Recovery-{0}-{1}.json' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), ([guid]::NewGuid().ToString('N'))
    $out = Join-Path $dir.FullName $name
    # CreateNew refuses collisions rather than replacing prior reports.
    $stream = [IO.File]::Open($out, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $writer = New-Object IO.StreamWriter($stream, (New-Object Text.UTF8Encoding($false)))
        try { $writer.Write(($report | ConvertTo-Json -Depth 8)) } finally { $writer.Dispose() }
    } finally { $stream.Dispose() }
    $results | Select-Object Name,Status,Error | Format-Table -Wrap -AutoSize | Out-Host
    Write-Host "Report: $out"
    Write-Host 'Review unavailable checks; this is not a hardware health or malware clearance.'
    if ($results.Where({ $_.Status -eq 'Unavailable' }).Count -gt 0) { exit 2 }
    exit 0
} catch {
    Write-Error -Message ("Recovery inventory failed: " + $_.Exception.Message) -ErrorAction Continue
    exit 1
}

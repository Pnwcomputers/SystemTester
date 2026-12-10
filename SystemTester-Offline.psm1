#Requires -Version 5.1
# Read-only evidence helpers. Every filesystem traversal has a finite entry budget.
function Get-PnwcObservedItem {
    param([Parameter(Mandatory)][string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.PSProvider.Name -ne 'FileSystem') { throw 'A filesystem path is required.' }
    $current = $item
    while ($current) {
        if ($current.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Redirected offline path refused: $($current.FullName)" }
        if ($current.PSIsContainer) { $current = $current.Parent } else { $current = $current.Directory }
    }
    return $item
}

function Get-PnwcDirectoryEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Filter = '*',
        [ValidateRange(1,5000)][int]$Limit = 250
    )
    $data = New-Object 'System.Collections.Generic.List[object]'
    $errors = New-Object 'System.Collections.Generic.List[string]'
    $visited = 0; $truncated = $false; $skipped = 0; $iterator = $null
    try {
        $directory = Get-PnwcObservedItem $Path
        if (-not $directory.PSIsContainer) { throw 'Evidence path is not a directory.' }
        # Unlike Sort-Object | Select-Object, this stops enumeration at Limit+1.
        $iterator = [IO.Directory]::EnumerateFileSystemEntries($directory.FullName, $Filter).GetEnumerator()
        while ($iterator.MoveNext()) {
            if ($visited -ge $Limit) { $truncated = $true; break }
            $visited++
            try {
                $item = Get-PnwcObservedItem $iterator.Current
                if ($item.PSIsContainer) { $skipped++; continue }
                $data.Add([pscustomobject]@{ Name = $item.Name; Length = $item.Length; LastWriteTimeUtc = $item.LastWriteTimeUtc.ToString('o'); Encrypted = [bool]($item.Attributes -band [IO.FileAttributes]::Encrypted) })
            } catch { $errors.Add($_.Exception.Message) }
        }
    } catch { $errors.Add($_.Exception.Message) }
    finally { if ($iterator -is [IDisposable]) { $iterator.Dispose() } }
    $status = if ($errors.Count -gt 0 -and $visited -eq 0) { 'Unavailable' } elseif ($errors.Count -gt 0 -or $truncated -or $skipped) { 'Partial' } elseif ($data.Count -eq 0) { 'NoItems' } else { 'Collected' }
    [pscustomobject]@{ Status = $status; Data = $data.ToArray(); Error = ($errors -join '; '); Limit = $Limit; ObservedEntries = $visited; Truncated = $truncated; SkippedDirectories = $skipped; Scope = 'Nonrecursive metadata in enumeration order; not a complete or newest-first inventory.' }
}

function Get-PnwcEfsEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [ValidateRange(1,5000)][int]$Limit = 250)
    $data = New-Object 'System.Collections.Generic.List[object]'
    $errors = New-Object 'System.Collections.Generic.List[string]'
    $queue = New-Object 'System.Collections.Generic.Queue[object]'
    $visited = 0; $truncated = $false; $skipped = 0
    try {
        $root = Get-PnwcObservedItem $Path
        if (-not $root.PSIsContainer) { throw 'EFS sample root is not a directory.' }
        $queue.Enqueue([pscustomobject]@{ Path = $root.FullName; Depth = 0 })
        while ($queue.Count -gt 0 -and -not $truncated) {
            $entry = $queue.Dequeue(); $iterator = $null
            try {
                # Recheck queued ancestors before opening each directory.
                $directory = Get-PnwcObservedItem $entry.Path
                $iterator = [IO.Directory]::EnumerateFileSystemEntries($directory.FullName).GetEnumerator()
                while ($iterator.MoveNext()) {
                    if ($visited -ge $Limit) { $truncated = $true; break }
                    $visited++
                    try {
                        $item = Get-PnwcObservedItem $iterator.Current
                        $encrypted = [bool]($item.Attributes -band [IO.FileAttributes]::Encrypted)
                        if ($encrypted) { $data.Add([pscustomobject]@{ RelativePath = $item.FullName.Substring($root.FullName.TrimEnd('\').Length).TrimStart('\'); Directory = $item.PSIsContainer; EncryptedAttribute = $true }) }
                        if ($item.PSIsContainer) {
                            if ($entry.Depth -lt 1) { $queue.Enqueue([pscustomobject]@{ Path = $item.FullName; Depth = $entry.Depth + 1 }) } else { $skipped++ }
                        }
                    } catch { $errors.Add($_.Exception.Message) }
                }
            } catch { $errors.Add($_.Exception.Message) }
            finally { if ($iterator -is [IDisposable]) { $iterator.Dispose() } }
        }
    } catch { $errors.Add($_.Exception.Message) }
    $status = if ($errors.Count -gt 0 -and $visited -eq 0) { 'Unavailable' } elseif ($errors.Count -gt 0 -or $truncated -or $skipped) { 'Partial' } else { 'Collected' }
    [pscustomobject]@{ Status = $status; Data = $data.ToArray(); Error = ($errors -join '; '); Limit = $Limit; ObservedEntries = $visited; Truncated = $truncated; SkippedDeeperDirectories = $skipped; Scope = 'Encrypted attributes only: Users and immediate profile children, at most two directory levels. No decryption, certificate/key search or content reads. An empty sample does not establish EFS absence.' }
}

function Get-PnwcEventEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [ValidateRange(1,500)][int]$Limit = 50)
    try {
        $file = Get-PnwcObservedItem $Path
        if ($file.PSIsContainer) { throw 'An event log file is required.' }
        $items = @(Get-WinEvent -Path $file.FullName -MaxEvents ($Limit + 1) -ErrorAction Stop | Select-Object TimeCreated,Id,Level,ProviderName,RecordId)
        $truncated = $items.Count -gt $Limit
        [pscustomobject]@{ Status = $(if ($truncated) { 'Partial' } elseif ($items.Count -eq 0) { 'NoItems' } else { 'Collected' }); Data = @($items | Select-Object -First $Limit); Error = $null; Limit = $Limit; Truncated = $truncated; Scope = 'Bounded event records; messages and binary payloads excluded. Parsing time depends on the event provider and log.' }
    } catch {
        $empty = $_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*'
        [pscustomobject]@{ Status = $(if ($empty) { 'NoItems' } else { 'Unavailable' }); Data = @(); Error = $(if ($empty) { $null } else { $_.Exception.Message }); Limit = $Limit; Truncated = $false; Scope = 'Bounded event records; provider failures do not establish absence.' }
    }
}

function Get-PnwcBitLockerEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z]:$')][string]$DriveLetter)
    $errors = New-Object 'System.Collections.Generic.List[string]'
    $data = [ordered]@{ DriveLetter = $DriveLetter; ProtectionStatus = $null; ConversionStatus = $null; LockStatus = $null }
    $collected = 0
    try {
        $volumes = @(Get-CimInstance -Namespace 'root\CIMV2\Security\MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -Filter "DriveLetter='$DriveLetter'" -OperationTimeoutSec 10 -ErrorAction Stop)
        if ($volumes.Count -ne 1) { throw 'Exactly one selected BitLocker provider volume was not available; encryption absence is not established.' }
        foreach ($property in @('ProtectionStatus','ConversionStatus','LockStatus')) {
            try {
                # Only this fixed read-only status-method allowlist is invoked.
                $arguments = @{}
                if ($property -eq 'ConversionStatus') { $arguments.PrecisionFactor = [uint32]0 }
                $value = Invoke-CimMethod -InputObject $volumes[0] -MethodName ('Get' + $property) -Arguments $arguments -OperationTimeoutSec 10 -ErrorAction Stop
                if ($null -eq $value.ReturnValue -or $value.ReturnValue -ne 0 -or $null -eq $value.$property) { throw "Provider status method failed: Get$property; return=$($value.ReturnValue)" }
                $data[$property] = $value.$property
                $collected++
            } catch { $errors.Add($_.Exception.Message) }
        }
    } catch { $errors.Add($_.Exception.Message) }
    $status = if ($collected -eq 0) { 'Unavailable' } elseif ($errors.Count -gt 0 -or $data.ProtectionStatus -eq 2) { 'Partial' } else { 'Collected' }
    [pscustomobject]@{ Status = $status; Data = @([pscustomobject]$data); Error = ($errors -join '; '); Scope = 'Selected volume, read-only BitLocker status methods only; no unlock, protector or key queries. Each CIM operation requests a 10-second operation timeout; this is not a whole-run deadline.' }
}

function Get-PnwcWindowsEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WindowsPath)
    try {
        $root = Get-PnwcObservedItem $WindowsPath
        $kernel = Get-PnwcObservedItem (Join-Path $root.FullName 'System32\ntoskrnl.exe')
        $hive = Get-PnwcObservedItem (Join-Path $root.FullName 'System32\config\SYSTEM')
        if (-not $root.PSIsContainer -or $kernel.PSIsContainer -or $hive.PSIsContainer) { throw 'Expected Windows directory and kernel/SYSTEM files were not observed.' }
        [pscustomobject]@{ Status = 'Collected'; Data = @([pscustomobject]@{ Root = $root.FullName; KernelVersion = $kernel.VersionInfo.FileVersion; SystemHivePresent = $true }); Error = $null; Scope = 'Installation candidate from two fixed paths only. Does not establish bootability, OS integrity or a trusted version. Registry hive is not loaded or parsed.' }
    } catch {
        [pscustomobject]@{ Status = 'Unavailable'; Data = @(); Error = $_.Exception.Message; Scope = 'Missing or inaccessible fixed paths do not establish absence of Windows.' }
    }
}

Export-ModuleMember -Function Get-PnwcObservedItem,Get-PnwcDirectoryEvidence,Get-PnwcEfsEvidence,Get-PnwcEventEvidence,Get-PnwcBitLockerEvidence,Get-PnwcWindowsEvidence

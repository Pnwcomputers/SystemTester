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
    param(
        [Parameter(Mandatory)][string]$Path,
        [ValidateRange(1,500)][int]$Limit = 50,
        # Optional fixed query from this module; callers do not pass user text.
        [ValidateLength(1,2048)][string]$FilterXPath
    )
    try {
        $file = Get-PnwcObservedItem $Path
        if ($file.PSIsContainer) { throw 'An event log file is required.' }
        $query = @{ Path = $file.FullName; MaxEvents = ($Limit + 1); ErrorAction = 'Stop' }
        if ($FilterXPath) { $query.FilterXPath = $FilterXPath }
        $items = @(Get-WinEvent @query | Select-Object TimeCreated,Id,Level,ProviderName,RecordId)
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

# Fixed System-log query: unexpected shutdowns, recorded bug checks and storage
# errors. Provider names differ across Windows releases, so both NTFS names are
# included. A provider/query failure is reported as Unavailable by the caller.
$script:CrashStorageEventXPath = "*[System[(Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=41) or " +
    "(Provider[@Name='EventLog'] and EventID=6008) or " +
    "(Provider[@Name='Microsoft-Windows-WER-SystemErrorReporting'] and EventID=1001) or " +
    "(Provider[@Name='disk'] and (EventID=7 or EventID=11 or EventID=51 or EventID=153)) or " +
    "((Provider[@Name='Ntfs'] or Provider[@Name='Microsoft-Windows-Ntfs']) and EventID=55)]]"

function Get-PnwcCrashStorageEventEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [ValidateRange(1,500)][int]$Limit = 50)
    $evidence = Get-PnwcEventEvidence -Path $Path -Limit $Limit -FilterXPath $script:CrashStorageEventXPath
    $evidence.Scope = 'Fixed System-log selection: Kernel-Power 41, EventLog 6008, WER bug check 1001, disk 7/11/51/153 and NTFS 55; newest first; metadata only. ' +
        'No matching records does not establish a healthy disk or clean shutdown history; a cleared or rotated log hides older events.'
    $evidence
}

function Read-PnwcDumpHeader {
    <#
    Reads at most the first 96 bytes of one dump file. Only the kernel dump
    signature, bug check code and four parameters are decoded (DUMP_HEADER64
    "PAGEDU64": code at 0x38, 64-bit parameters at 0x40; DUMP_HEADER32
    "PAGEDUMP": code at 0x28, 32-bit parameters at 0x2C). Nothing else in the
    file is parsed, loaded or symbolised.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $item = Get-PnwcObservedItem $Path
    if ($item.PSIsContainer) { throw 'A dump file is required.' }
    $buffer = New-Object byte[] 96
    $read = 0
    $stream = [IO.File]::Open($item.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    try {
        while ($read -lt $buffer.Length) {
            $count = $stream.Read($buffer, $read, $buffer.Length - $read)
            if ($count -le 0) { break }
            $read += $count
        }
    } finally { $stream.Dispose() }
    $signature = if ($read -ge 8) { [Text.Encoding]::ASCII.GetString($buffer, 0, 8) } else { $null }
    $format = 'Unrecognized'; $code = $null; $parameters = @()
    if ($signature -ceq 'PAGEDU64' -and $read -ge 0x60) {
        $format = 'Kernel64'
        $code = [BitConverter]::ToUInt32($buffer, 0x38)
        $parameters = @(0x40, 0x48, 0x50, 0x58 | ForEach-Object { '0x{0:X16}' -f [BitConverter]::ToUInt64($buffer, $_) })
    } elseif ($signature -ceq 'PAGEDUMP' -and $read -ge 0x3C) {
        $format = 'Kernel32'
        $code = [BitConverter]::ToUInt32($buffer, 0x28)
        $parameters = @(0x2C, 0x30, 0x34, 0x38 | ForEach-Object { '0x{0:X8}' -f [BitConverter]::ToUInt32($buffer, $_) })
    } elseif ($signature -and $signature.StartsWith('MDMP')) {
        $format = 'UserModeMinidump'
    } elseif ($signature -and $signature.StartsWith('PAGE')) {
        $format = 'TruncatedKernelHeader'
    }
    [pscustomobject]@{
        Name = $item.Name; Length = $item.Length; LastWriteTimeUtc = $item.LastWriteTimeUtc.ToString('o')
        HeaderFormat = $format; BugCheckCode = $(if ($null -ne $code) { '0x{0:X8}' -f $code } else { $null })
        BugCheckParameters = $parameters; HeaderBytesRead = $read
    }
}

function Get-PnwcCrashDumpEvidence {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WindowsPath, [ValidateRange(1,500)][int]$Limit = 50)
    $data = New-Object 'System.Collections.Generic.List[object]'
    $errors = New-Object 'System.Collections.Generic.List[string]'
    $visited = 0; $truncated = $false; $unrecognized = 0; $iterator = $null; $visible = 0
    try {
        $root = Get-PnwcObservedItem $WindowsPath
        if (-not $root.PSIsContainer) { throw 'Windows path is not a directory.' }
        $memory = Join-Path $root.FullName 'MEMORY.DMP'
        if (Test-Path -LiteralPath $memory -ErrorAction Stop) {
            $visible++
            try { $data.Add((Read-PnwcDumpHeader $memory)) } catch { $errors.Add($_.Exception.Message) }
        }
        $minidump = Join-Path $root.FullName 'Minidump'
        if (Test-Path -LiteralPath $minidump -PathType Container -ErrorAction Stop) {
            $visible++
            $directory = Get-PnwcObservedItem $minidump
            $iterator = [IO.Directory]::EnumerateFiles($directory.FullName, '*.dmp').GetEnumerator()
            while ($iterator.MoveNext()) {
                if ($visited -ge $Limit) { $truncated = $true; break }
                $visited++
                try { $data.Add((Read-PnwcDumpHeader $iterator.Current)) } catch { $errors.Add($_.Exception.Message) }
            }
        }
    } catch { $errors.Add($_.Exception.Message) }
    finally { if ($iterator -is [IDisposable]) { $iterator.Dispose() } }
    foreach ($entry in $data) { if ($entry.HeaderFormat -notin @('Kernel64','Kernel32')) { $unrecognized++ } }
    $status = if ($errors.Count -gt 0 -and $data.Count -eq 0) { 'Unavailable' } elseif ($errors.Count -gt 0 -or $truncated -or $unrecognized) { 'Partial' } elseif ($visible -eq 0 -or $data.Count -eq 0) { 'NoItems' } else { 'Collected' }
    [pscustomobject]@{
        Status = $status; Data = $data.ToArray(); Error = ($errors -join '; '); Limit = $Limit; ObservedMinidumps = $visited; Truncated = $truncated; UnrecognizedHeaders = $unrecognized
        Scope = 'MEMORY.DMP and up to Limit Minidump\*.dmp files in enumeration order; first 96 bytes only. Bug check code and parameters as recorded in the header; no symbols, stack or faulting module. A code is a starting point, not a root cause. No visible dump does not establish that no crash occurred.'
    }
}

function Get-PnwcTextTailEvidence {
    <# Reads only the last MaxBytes of a text log (UTF-16LE with BOM or UTF-8). #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [ValidateRange(1024,1048576)][int]$MaxBytes = 65536, [ValidateRange(1,2000)][int]$MaxLines = 200)
    try {
        if (-not (Test-Path -LiteralPath $Path -ErrorAction Stop)) {
            return [pscustomobject]@{ Status = 'NoItems'; Data = @(); Error = $null; Truncated = $false; Scope = 'File not visible; absence of the underlying event is not established.' }
        }
        $file = Get-PnwcObservedItem $Path
        if ($file.PSIsContainer) { throw 'A text log file is required.' }
        $stream = [IO.File]::Open($file.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
        try {
            $bom = New-Object byte[] 3
            $bomRead = $stream.Read($bom, 0, 3)
            $unicode = $bomRead -ge 2 -and $bom[0] -eq 0xFF -and $bom[1] -eq 0xFE
            $origin = if ($unicode) { 2 } elseif ($bomRead -eq 3 -and $bom[0] -eq 0xEF -and $bom[1] -eq 0xBB -and $bom[2] -eq 0xBF) { 3 } else { 0 }
            $start = [Math]::Max([int64]$origin, $stream.Length - $MaxBytes)
            if ($unicode -and ($start % 2) -ne 0) { $start++ }
            [void]$stream.Seek($start, [IO.SeekOrigin]::Begin)
            $bytes = New-Object byte[] ([int]($stream.Length - $start))
            $read = 0
            while ($read -lt $bytes.Length) {
                $count = $stream.Read($bytes, $read, $bytes.Length - $read)
                if ($count -le 0) { break }
                $read += $count
            }
            $truncatedBytes = $start -gt $origin
        } finally { $stream.Dispose() }
        $encoding = if ($unicode) { [Text.Encoding]::Unicode } else { New-Object Text.UTF8Encoding($false) }
        $text = $encoding.GetString($bytes, 0, $read) -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', ''
        $lines = @($text -split "\r?\n")
        if ($truncatedBytes -and $lines.Count -gt 1) { $lines = @($lines | Select-Object -Skip 1) }
        $truncatedLines = $lines.Count -gt $MaxLines
        $lines = @($lines | Select-Object -Last $MaxLines)
        $truncated = $truncatedBytes -or $truncatedLines
        [pscustomobject]@{
            Status = $(if ($truncated) { 'Partial' } elseif ($text.Trim().Length -eq 0) { 'NoItems' } else { 'Collected' })
            Data = @([pscustomobject]@{ Name = $file.Name; Length = $file.Length; LastWriteTimeUtc = $file.LastWriteTimeUtc.ToString('o'); Encoding = $(if ($unicode) { 'UTF-16LE' } else { 'UTF-8/ANSI' }); Lines = $lines })
            Error = $null; Truncated = $truncated
            Scope = "Last $MaxBytes bytes and at most $MaxLines lines; control characters removed; earlier entries omitted when truncated. Log text is a recorded claim, not verified diagnosis."
        }
    } catch {
        [pscustomobject]@{ Status = 'Unavailable'; Data = @(); Error = $_.Exception.Message; Truncated = $false; Scope = 'Unreadable log does not establish absence.' }
    }
}

function Get-PnwcServicingEvidence {
    <# Metadata for fixed servicing markers only. Files are not opened or parsed. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WindowsPath)
    try {
        $root = Get-PnwcObservedItem $WindowsPath
        if (-not $root.PSIsContainer) { throw 'Windows path is not a directory.' }
        $data = foreach ($relative in @('WinSxS\pending.xml', 'WinSxS\reboot.xml', 'Logs\CBS\CBS.log')) {
            $path = Join-Path $root.FullName $relative
            if (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction Stop) {
                $item = Get-PnwcObservedItem $path
                [pscustomobject]@{ RelativePath = $relative; Visible = $true; Length = $item.Length; LastWriteTimeUtc = $item.LastWriteTimeUtc.ToString('o') }
            } else { [pscustomobject]@{ RelativePath = $relative; Visible = $false; Length = $null; LastWriteTimeUtc = $null } }
        }
        [pscustomobject]@{ Status = 'Collected'; Data = @($data); Error = $null; Scope = 'Visibility, size and time of fixed servicing files. A visible pending.xml indicates queued component servicing that may affect boot; contents are not read. Not visible does not prove absence.' }
    } catch {
        [pscustomobject]@{ Status = 'Unavailable'; Data = @(); Error = $_.Exception.Message; Scope = 'Inaccessible servicing paths do not establish a clean servicing state.' }
    }
}

Export-ModuleMember -Function Get-PnwcObservedItem,Get-PnwcDirectoryEvidence,Get-PnwcEfsEvidence,Get-PnwcEventEvidence,Get-PnwcBitLockerEvidence,Get-PnwcWindowsEvidence,Get-PnwcCrashStorageEventEvidence,Read-PnwcDumpHeader,Get-PnwcCrashDumpEvidence,Get-PnwcTextTailEvidence,Get-PnwcServicingEvidence

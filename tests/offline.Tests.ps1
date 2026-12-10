# Disposable fixtures and mocked event records only. Never queries disks, CIM,
# real event logs, BitLocker, EFS keys, registry hives or a Windows installation.
$ErrorActionPreference = 'Stop'
$script:Assertions = 0
function Assert-Test([bool]$Condition, [string]$Because) {
    if (-not $Condition) { throw "FAIL: $Because" }
    $script:Assertions++
}
$modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'SystemTester-Offline.psm1'
$tokens = $null; $errors = $null
[void][Management.Automation.Language.Parser]::ParseFile($modulePath, [ref]$tokens, [ref]$errors)
Assert-Test ($errors.Count -eq 0) 'Offline module parses.'
$module = Import-Module $modulePath -Force -PassThru
$fixtureParent = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Temp'
$root = Join-Path $fixtureParent ('pnwc-offline-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
try {
    $inf = Join-Path $root 'INF'
    [void][IO.Directory]::CreateDirectory($inf)
    foreach ($i in 1..6) { [IO.File]::WriteAllText((Join-Path $inf "oem$i.inf"), 'fixture') }
    $bounded = Get-PnwcDirectoryEvidence -Path $inf -Filter 'oem*.inf' -Limit 2
    Assert-Test ($bounded.Status -eq 'Partial' -and $bounded.Truncated -and $bounded.ObservedEntries -eq 2 -and $bounded.Data.Count -eq 2) 'INF sampling stops after the entry cap plus one lookahead.'
    $complete = Get-PnwcDirectoryEvidence -Path $inf -Filter 'oem*.inf' -Limit 6
    Assert-Test ($complete.Status -eq 'Collected' -and -not $complete.Truncated -and $complete.Data.Count -eq 6) 'An exactly full inventory is complete when no lookahead entry exists.'
    $empty = Get-PnwcDirectoryEvidence -Path $inf -Filter '*.dmp' -Limit 2
    Assert-Test ($empty.Status -eq 'NoItems' -and $empty.Data.Count -eq 0) 'An enumerable empty filtered directory differs from a missing directory.'
    $missing = Get-PnwcDirectoryEvidence -Path (Join-Path $root 'missing') -Limit 2
    Assert-Test ($missing.Status -eq 'Unavailable' -and $missing.Error) 'Missing evidence does not imply a clean observation.'
    $windows = Join-Path $root 'Windows'
    [void][IO.Directory]::CreateDirectory((Join-Path $windows 'System32\config'))
    [IO.File]::WriteAllText((Join-Path $windows 'System32\ntoskrnl.exe'), 'not executable: metadata fixture')
    [IO.File]::WriteAllText((Join-Path $windows 'System32\config\SYSTEM'), 'not a hive: metadata fixture')
    $candidate = Get-PnwcWindowsEvidence -WindowsPath $windows
    Assert-Test ($candidate.Status -eq 'Collected' -and $candidate.Scope -match 'candidate' -and $candidate.Data[0].SystemHivePresent) 'Fixed-file observations remain installation candidates without loading or parsing fixture contents.'
    [IO.File]::Delete((Join-Path $windows 'System32\config\SYSTEM'))
    [void][IO.Directory]::CreateDirectory((Join-Path $windows 'System32\config\SYSTEM'))
    $invalidCandidate = Get-PnwcWindowsEvidence -WindowsPath $windows
    Assert-Test ($invalidCandidate.Status -eq 'Unavailable') 'A directory named SYSTEM must not stand in for the hive file.'

    $users = Join-Path $root 'Users'
    $profile = Join-Path $users 'Fixture'
    $deep = Join-Path $profile 'Documents'
    [void][IO.Directory]::CreateDirectory($deep)
    $fakeEncrypted = Join-Path $profile 'encrypted.fixture'
    [IO.File]::WriteAllText($fakeEncrypted, 'ordinary file, EFS attribute is mocked below')
    [IO.File]::WriteAllText((Join-Path $deep 'not-inspected.fixture'), 'ordinary file')
    & $module {
        param($FakePath)
        $script:FakeEncryptedPath = $FakePath
        $script:OriginalObserved = ${function:Get-PnwcObservedItem}
        function script:Get-PnwcObservedItem {
            param([string]$Path)
            $item = & $script:OriginalObserved -Path $Path
            if ($item.FullName -eq $script:FakeEncryptedPath) {
                # Return a data object, never set real filesystem attributes.
                return [pscustomobject]@{ FullName = $item.FullName; Attributes = [IO.FileAttributes]::Encrypted; PSIsContainer = $false }
            }
            return $item
        }
    } $fakeEncrypted
    $efs = Get-PnwcEfsEvidence -Path $users -Limit 20
    Assert-Test ($efs.Status -eq 'Partial' -and $efs.SkippedDeeperDirectories -eq 1 -and $efs.Data.Count -eq 1) 'EFS sampling identifies mocked encrypted attributes and reports omitted deeper directories.'
    Assert-Test ($efs.Data[0].RelativePath -eq 'Fixture\encrypted.fixture' -and $efs.Scope -match 'does not establish EFS absence') 'EFS output identifies its limited sample without claiming absence.'
    $smallEfs = Get-PnwcEfsEvidence -Path $users -Limit 1
    Assert-Test ($smallEfs.Truncated -and $smallEfs.ObservedEntries -eq 1) 'EFS sampling obeys one global entry budget.'
    & $module { Set-Item -Path function:script:Get-PnwcObservedItem -Value $script:OriginalObserved }

    $evtx = Join-Path $root 'System.evtx'
    [IO.File]::WriteAllText($evtx, 'not a real event log')
    & $module {
        $script:RequestedEvents = 0
        function script:Get-WinEvent {
            param($Path, $MaxEvents, $ErrorAction)
            $script:RequestedEvents = $MaxEvents
            foreach ($i in 1..$MaxEvents) { [pscustomobject]@{ Id = $i; RecordId = $i; ProviderName = 'fixture'; TimeCreated = [datetime]::UtcNow; Level = 4; Message = 'must not export' } }
        }
    }
    $events = Get-PnwcEventEvidence -Path $evtx -Limit 3
    Assert-Test ($events.Status -eq 'Partial' -and $events.Truncated -and $events.Data.Count -eq 3) 'Event cap uses one extra record to identify truncation.'
    Assert-Test ((& $module { $script:RequestedEvents }) -eq 4) 'Provider request is bounded to the limit plus one.'
    Assert-Test ($events.Data[0].PSObject.Properties.Name -notcontains 'Message') 'Event payloads and messages are excluded.'
    & $module { function script:Get-WinEvent { throw 'simulated event provider failure' } }
    $badEvents = Get-PnwcEventEvidence -Path $evtx -Limit 3
    Assert-Test ($badEvents.Status -eq 'Unavailable' -and $badEvents.Error -match 'simulated') 'Event provider failure remains unavailable.'

    & $module {
        $script:BitLockerMethods = @()
        function script:Get-CimInstance { param($Namespace,$ClassName,$Filter,$OperationTimeoutSec,$ErrorAction) [pscustomobject]@{ DriveLetter = 'Z:' } }
        function script:Invoke-CimMethod {
            param($InputObject,$MethodName,$Arguments,$OperationTimeoutSec,$ErrorAction)
            if ($OperationTimeoutSec -ne 10) { throw 'Missing bounded operation timeout.' }
            $script:BitLockerMethods += $MethodName
            switch ($MethodName) {
                'GetProtectionStatus' { [pscustomobject]@{ ReturnValue = 0; ProtectionStatus = 1 } }
                'GetConversionStatus' { [pscustomobject]@{ ReturnValue = 0; ConversionStatus = 1 } }
                'GetLockStatus' { [pscustomobject]@{ ReturnValue = 0; LockStatus = 1 } }
                default { throw 'Non-status BitLocker method refused by fixture.' }
            }
        }
    }
    $bitlocker = Get-PnwcBitLockerEvidence -DriveLetter 'Z:'
    Assert-Test ($bitlocker.Status -eq 'Collected' -and $bitlocker.Data[0].LockStatus -eq 1) 'Read-only method results preserve locked status without unlocking.'
    Assert-Test (((& $module { $script:BitLockerMethods }) -join ',') -eq 'GetProtectionStatus,GetConversionStatus,GetLockStatus') 'Only the fixed status allowlist is called.'
    & $module { function script:Invoke-CimMethod { [pscustomobject]@{ ReturnValue = 5 } } }
    $failedBitlocker = Get-PnwcBitLockerEvidence -DriveLetter 'Z:'
    Assert-Test ($failedBitlocker.Status -eq 'Unavailable' -and $null -eq $failedBitlocker.Data[0].LockStatus) 'Nonzero method results do not claim an unlocked or unencrypted volume.'

    # Crash dump headers: generated byte arrays only, never a real dump.
    function New-DumpFixture([string]$Path, [string]$Signature, [hashtable]$Fields, [int]$Size = 4096) {
        $bytes = New-Object byte[] $Size
        $sig = [Text.Encoding]::ASCII.GetBytes($Signature)
        [Array]::Copy($sig, $bytes, [Math]::Min($sig.Length, $Size))
        foreach ($offset in $Fields.Keys) {
            $value = $Fields[$offset]
            $raw = if ($value -is [uint64]) { [BitConverter]::GetBytes([uint64]$value) } else { [BitConverter]::GetBytes([uint32]$value) }
            [Array]::Copy($raw, 0, $bytes, [int]$offset, $raw.Length)
        }
        [IO.File]::WriteAllBytes($Path, $bytes)
    }
    $dumpWindows = Join-Path $root 'DumpWindows'
    $minidumps = Join-Path $dumpWindows 'Minidump'
    [void][IO.Directory]::CreateDirectory($minidumps)
    New-DumpFixture (Join-Path $dumpWindows 'MEMORY.DMP') 'PAGEDU64' @{ 0x38 = [uint32]0x0000009F; 0x40 = [uint64]3; 0x48 = [uint64]0x1234; 0x50 = [uint64]0; 0x58 = [uint64]::Parse('FFFFF80000000000', [Globalization.NumberStyles]::HexNumber) }
    New-DumpFixture (Join-Path $minidumps '121026-01.dmp') 'PAGEDU64' @{ 0x38 = [uint32]0x000000D1; 0x40 = [uint64]0x10 }
    New-DumpFixture (Join-Path $minidumps '121026-02.dmp') 'PAGEDUMP' @{ 0x28 = [uint32]0x0000007E; 0x2C = [uint32]::Parse('C0000005', [Globalization.NumberStyles]::HexNumber) }
    $dumpOnly = Get-PnwcCrashDumpEvidence -WindowsPath $dumpWindows -Limit 10
    Assert-Test ($dumpOnly.Status -eq 'Collected' -and $dumpOnly.Data.Count -eq 3 -and $dumpOnly.UnrecognizedHeaders -eq 0) 'Recognized kernel dump headers are collected from MEMORY.DMP and Minidump.'
    $memoryHeader = @($dumpOnly.Data | Where-Object Name -eq 'MEMORY.DMP')[0]
    Assert-Test ($memoryHeader.HeaderFormat -eq 'Kernel64' -and $memoryHeader.BugCheckCode -eq '0x0000009F' -and $memoryHeader.BugCheckParameters[1] -eq '0x0000000000001234' -and $memoryHeader.BugCheckParameters[3] -eq '0xFFFFF80000000000') '64-bit header decodes the code at 0x38 and parameters at 0x40.'
    $x86Header = @($dumpOnly.Data | Where-Object HeaderFormat -eq 'Kernel32')[0]
    Assert-Test ($x86Header.BugCheckCode -eq '0x0000007E' -and $x86Header.BugCheckParameters[0] -eq '0xC0000005' -and $x86Header.HeaderBytesRead -eq 96) '32-bit header decodes the code at 0x28 and reads only 96 bytes.'
    New-DumpFixture (Join-Path $minidumps 'user.dmp') 'MDMP' @{}
    New-DumpFixture (Join-Path $minidumps 'short.dmp') 'PAGEDU64' @{} 20
    $mixed = Get-PnwcCrashDumpEvidence -WindowsPath $dumpWindows -Limit 10
    Assert-Test ($mixed.Status -eq 'Partial' -and $mixed.UnrecognizedHeaders -eq 2) 'User-mode and truncated headers are reported, not silently decoded.'
    Assert-Test (@($mixed.Data | Where-Object HeaderFormat -eq 'TruncatedKernelHeader')[0].BugCheckCode -eq $null) 'A short kernel header never yields a bug check code.'
    $cappedDumps = Get-PnwcCrashDumpEvidence -WindowsPath $dumpWindows -Limit 1
    Assert-Test ($cappedDumps.Truncated -and $cappedDumps.ObservedMinidumps -eq 1 -and $cappedDumps.Status -eq 'Partial') 'Minidump header reads obey the file cap plus one lookahead.'
    $noDumps = Get-PnwcCrashDumpEvidence -WindowsPath $windows -Limit 5
    Assert-Test ($noDumps.Status -eq 'NoItems' -and $noDumps.Scope -match 'does not establish that no crash occurred') 'No visible dump is reported without a no-crash claim.'

    # Startup Repair log tail: generated UTF-16LE text with a BOM.
    $srt = Join-Path $root 'SrtTrail.txt'
    $srtText = (1..3000 | ForEach-Object { "Root cause found: fixture line $_" }) -join "`r`n"
    [IO.File]::WriteAllText($srt, "first line`r`n" + $srtText, [Text.Encoding]::Unicode)
    $tail = Get-PnwcTextTailEvidence -Path $srt -MaxBytes 4096 -MaxLines 20
    Assert-Test ($tail.Status -eq 'Partial' -and $tail.Truncated -and $tail.Data[0].Encoding -eq 'UTF-16LE' -and $tail.Data[0].Lines.Count -le 20) 'Large logs are tail-bounded and marked partial.'
    Assert-Test ($tail.Data[0].Lines[-1] -eq 'Root cause found: fixture line 3000' -and -not ($tail.Data[0].Lines -contains 'first line')) 'Tail keeps the newest complete lines and omits earlier entries.'
    $smallLog = Join-Path $root 'small.txt'
    [IO.File]::WriteAllText($smallLog, "abc`r`ndef", (New-Object Text.UTF8Encoding($false)))
    $small = Get-PnwcTextTailEvidence -Path $smallLog
    Assert-Test ($small.Status -eq 'Collected' -and ($small.Data[0].Lines -join '|') -eq 'abc|def') 'Small BOM-less UTF-8 logs are read from byte zero.'
    $absentLog = Get-PnwcTextTailEvidence -Path (Join-Path $root 'missing.txt')
    Assert-Test ($absentLog.Status -eq 'NoItems' -and $absentLog.Scope -match 'not established') 'A missing log is not a clean observation.'

    # Servicing markers: names only, contents never opened.
    $servicingWindows = Join-Path $root 'ServicingWindows'
    [void][IO.Directory]::CreateDirectory((Join-Path $servicingWindows 'WinSxS'))
    [IO.File]::WriteAllText((Join-Path $servicingWindows 'WinSxS\pending.xml'), '<not parsed/>')
    $servicing = Get-PnwcServicingEvidence -WindowsPath $servicingWindows
    $pendingEntry = @($servicing.Data | Where-Object RelativePath -eq 'WinSxS\pending.xml')[0]
    Assert-Test ($servicing.Status -eq 'Collected' -and $pendingEntry.Visible -and @($servicing.Data | Where-Object { -not $_.Visible }).Count -eq 2) 'Pending servicing marker visibility is recorded with absent markers listed.'
    Assert-Test ((Get-PnwcServicingEvidence -WindowsPath (Join-Path $root 'nowhere')).Status -eq 'Unavailable') 'Inaccessible servicing root is unavailable.'

    # Crash/storage event selection passes one fixed XPath to the provider.
    & $module {
        $script:SeenXPath = $null
        function script:Get-WinEvent {
            param($Path, $MaxEvents, $FilterXPath, $ErrorAction)
            $script:SeenXPath = $FilterXPath
            [pscustomobject]@{ Id = 41; RecordId = 9; ProviderName = 'Microsoft-Windows-Kernel-Power'; TimeCreated = [datetime]::UtcNow; Level = 1; Message = 'must not export' }
        }
    }
    $crashEvents = Get-PnwcCrashStorageEventEvidence -Path $evtx -Limit 5
    $seen = & $module { $script:SeenXPath }
    Assert-Test ($crashEvents.Status -eq 'Collected' -and $crashEvents.Data[0].Id -eq 41 -and $crashEvents.Scope -match 'Kernel-Power 41') 'Crash/storage events are collected with their fixed selection scope.'
    Assert-Test ($seen -match "Microsoft-Windows-Kernel-Power'\] and EventID=41" -and $seen -match "Provider\[@Name='disk'\]" -and $seen -match 'EventID=1001') 'The fixed XPath query is passed to the event provider.'
    & $module { function script:Get-WinEvent { throw 'The specified query is invalid' } }
    Assert-Test ((Get-PnwcCrashStorageEventEvidence -Path $evtx).Status -eq 'Unavailable') 'A rejected query is unavailable, never an empty clean log.'

    # Fixture junctions do not traverse any real data. A reparse path must fail
    # before traversal, including when hidden in an existing ancestor.
    $link = Join-Path $root 'redirect'
    [void](New-Item -ItemType Junction -Path $link -Target $inf)
    $redirected = Get-PnwcDirectoryEvidence -Path $link -Filter 'oem*.inf' -Limit 2
    Assert-Test ($redirected.Status -eq 'Unavailable' -and $redirected.Error -match 'Redirected') 'Offline inventory refuses a junction root.'
    [IO.Directory]::Delete($link)

    $wrapper = Join-Path $root 'recovery-wrapper.ps1'
    [IO.File]::WriteAllText($wrapper, @'
param($Recovery,$Cases)
function Get-CimInstance { throw 'fixture CIM provider unavailable' }
function Get-Disk { throw 'fixture disk provider unavailable' }
function Get-Partition { throw 'fixture partition provider unavailable' }
function Get-Volume { throw 'fixture volume provider unavailable' }
function Test-Path {
    param([string]$LiteralPath)
    if ($LiteralPath -like 'HKLM:*') { return $false }
    Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath
}
& $Recovery -CaseRoot $Cases -CaseId 'FIXTURE-RECOVERY'
exit $LASTEXITCODE
'@)
    $recovery = Join-Path (Split-Path -Parent $PSScriptRoot) 'SystemTester-Recovery.ps1'
    $cases = Join-Path $root 'cases'
    $engine = (Get-Process -Id $PID).Path
    try {
        $ErrorActionPreference = 'Continue'
        $output = & $engine -NoProfile -NonInteractive -File $wrapper $recovery $cases 2>&1 | Out-String
        $entryExit = $LASTEXITCODE
    } finally { $ErrorActionPreference = 'Stop' }
    Assert-Test ($entryExit -eq 2 -and $output -match 'fixture CIM provider unavailable') "Recovery direct entry preserves exit 2 for unavailable mocked providers. Actual: $entryExit $output"
    $stage = @(Get-ChildItem -LiteralPath (Join-Path $cases 'FIXTURE-RECOVERY\results') -Filter '*.json')
    $envelope = Get-Content -LiteralPath $stage[0].FullName -Raw | ConvertFrom-Json
    Assert-Test ($stage.Count -eq 1 -and $envelope.tool -eq 'SystemTester-Recovery' -and $envelope.status -eq 'Partial' -and $envelope.exitCode -eq 10 -and $envelope.nativeExitCode -eq 2) 'Recovery case mode emits the shared status envelope separately from process exit 2.'
    Assert-Test ($envelope.artifacts.Count -eq 3 -and $envelope.details.Checks.Count -eq 8) 'Recovery case links all three existing report formats and the provider ledger.'

    # Missing dependency after case initialization must retain a failed stage.
    $brokenEntry = Join-Path $root 'broken-entry'
    [void][IO.Directory]::CreateDirectory((Join-Path $brokenEntry 'toolkit'))
    Copy-Item -LiteralPath $recovery -Destination (Join-Path $brokenEntry 'SystemTester-Recovery.ps1')
    Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'toolkit\PNWC.Toolkit.psm1') -Destination (Join-Path $brokenEntry 'toolkit\PNWC.Toolkit.psm1')
    $failureCases = Join-Path $root 'failed-cases'
    try {
        $ErrorActionPreference = 'Continue'
        $failureOutput = & $engine -NoProfile -NonInteractive -File (Join-Path $brokenEntry 'SystemTester-Recovery.ps1') -CaseRoot $failureCases -CaseId FIXTURE-FAILURE 2>&1 | Out-String
        $failureExit = $LASTEXITCODE
    } finally { $ErrorActionPreference = 'Stop' }
    Assert-Test ($failureExit -eq 1 -and $failureOutput -match 'Recovery inventory failed') 'Setup failure preserves established process exit 1.'
    $failureStage = @(Get-ChildItem -LiteralPath (Join-Path $failureCases 'FIXTURE-FAILURE\results') -Filter '*.json')
    $failureEnvelope = Get-Content -LiteralPath $failureStage[0].FullName -Raw | ConvertFrom-Json
    Assert-Test ($failureStage.Count -eq 1 -and $failureEnvelope.status -eq 'Failed' -and $failureEnvelope.exitCode -eq 20 -and $failureEnvelope.nativeExitCode -eq 1) 'An initialized case retains a failed envelope when recovery setup fails.'
} finally {
    # Verified generated path under the temporary directory, never a source.
    if ([IO.Path]::GetFullPath($root).StartsWith([IO.Path]::GetFullPath($fixtureParent).TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    Remove-Module $module -Force
}
Write-Host "PASS: $script:Assertions bounded offline evidence assertions."
exit 0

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

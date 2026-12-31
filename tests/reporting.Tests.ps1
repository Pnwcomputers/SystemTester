# Synthetic regression test. Does not invoke the live suite, network or WMI.
$ErrorActionPreference = 'Stop'
$ScriptUnderTest = Join-Path (Split-Path -Parent $PSScriptRoot) 'SystemTester.ps1'
$tokens = $null
$parseErrors = $null
[void][Management.Automation.Language.Parser]::ParseFile($ScriptUnderTest, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors -join "`n") }

. $ScriptUnderTest -AutoRun -ExportCsv

$script:Assertions = 0
function Assert-Test {
    param([bool]$Condition, [string]$Because)
    if (-not $Condition) { throw "FAIL: $Because" }
    $script:Assertions++
}

$fixtureParent = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Temp'
$root = Join-Path $fixtureParent ("systemtester-fixture-" + [guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($root)

try {
    $SysinternalsPath = Join-Path $root 'native fixtures'
    [void][System.IO.Directory]::CreateDirectory($SysinternalsPath)
    $fixture = Join-Path $SysinternalsPath 'fixture.exe'
    if ($env:OS -eq 'Windows_NT') {
        Copy-Item -LiteralPath $env:ComSpec -Destination $fixture
        $ok = '/d /c echo fixture output'
        $bad = '/d /c exit /b 7'
    } else {
        [System.IO.File]::WriteAllText($fixture, '#!/bin/sh' + "`n" + 'echo fixture-output; exit "$1"' + "`n")
        & chmod +x $fixture
        if ($LASTEXITCODE) { throw 'Cannot make native fixture executable.' }
        $ok = '0'
        $bad = '7'
    }

    $script:IsAdmin = $false
    $script:TestResults = @()
    Invoke-Tool -ToolName 'missing' -Description 'Missing tool'
    Invoke-Tool -ToolName 'needsAdmin' -RequiresAdmin $true -Description 'Admin-only'
    Invoke-Tool -ToolName 'fixture' -ArgumentList $ok -Description ("M" + [char]0x00FC + "nchen check")
    Invoke-Tool -ToolName 'fixture' -ArgumentList $bad -Description '=not-formula'
    Assert-Test ($script:TestResults.Count -eq 4) 'Every attempted fixture must be recorded.'
    Assert-Test ($script:TestResults[0].Status -eq 'SKIPPED' -and $script:TestResults[0].Output -match 'Option 5') 'Missing native tools should record recovery guidance.'
    Assert-Test ($script:TestResults[1].Status -eq 'SKIPPED' -and $script:TestResults[1].Output -match 'administrator') 'Admin-only skip should be distinct.'
    Assert-Test ($script:TestResults[2].Status -eq 'SUCCESS' -and $script:TestResults[2].ExitCode -eq 0) 'Successful real native process should have exit zero.'
    Assert-Test ($script:TestResults[3].Status -eq 'FAILED' -and $script:TestResults[3].ExitCode -eq 7) 'Native failure must not masquerade as success.'
    Assert-Test ((Get-SystemTestAutoRunExitCode -ReportSaved $true -Results $script:TestResults) -eq 2) 'Saved report with a failure should return exit 2.'
    Assert-Test ((Get-SystemTestAutoRunExitCode -ReportSaved $true -Results $script:TestResults[0..2]) -eq 0) 'Skipped checks alone should not fail the run exit.'
    Assert-Test ((Get-SystemTestAutoRunExitCode -ReportSaved $false -Results $script:TestResults) -eq 3) 'Report failure must take precedence over test failures.'

    $fixtureRows = $script:TestResults
    $script:StartupRaceFixture = Join-Path $SysinternalsPath 'invalid.exe'
    [System.IO.File]::WriteAllText($script:StartupRaceFixture, 'fixture removed before execution')
    function Test-Path {
        param([string]$LiteralPath, [string]$PathType)
        if ($LiteralPath -eq $script:StartupRaceFixture) {
            # Simulate an executable disappearing after the preflight. An
            # invalid executable can trigger interactive OS handlers in PS7.
            [IO.File]::Delete($LiteralPath)
            return $true
        }
        Microsoft.PowerShell.Management\Test-Path @PSBoundParameters
    }
    try { Invoke-Tool -ToolName 'invalid' -Description 'Native startup race' }
    finally { Remove-Item function:Test-Path }
    Assert-Test ($script:TestResults[-1].Status -eq 'FAILED' -and $null -eq $script:TestResults[-1].ExitCode) 'An executable that cannot start should not reuse a previous native exit code.'
    $script:TestResults = $fixtureRows

    $ReportDir = Join-Path $root 'reports with spaces [literal]'
    Assert-Test (New-Report) 'The fixture report should save without prompting.'
    $csv = @(Get-ChildItem -LiteralPath $ReportDir -Filter '*.csv')
    $txt = @(Get-ChildItem -LiteralPath $ReportDir -Filter '*.txt')
    Assert-Test ($csv.Count -eq 1 -and $txt.Count -eq 2) 'One optional CSV and both default text reports are expected.'
    $rows = @(Import-Csv -LiteralPath $csv[0].FullName)
    Assert-Test ($rows.Count -eq 4 -and $rows[0].SchemaVersion -eq '1') 'CSV has a documented schema and one row per result.'
    Assert-Test ($rows[3].NativeExitCode -eq '7' -and $rows[0].NativeExitCode -eq '') 'CSV distinguishes native exit from missing result.'
    Assert-Test ($rows[2].Description -eq ("M" + [char]0x00FC + "nchen check")) 'Unicode labels must survive spreadsheet export.'
    Assert-Test ($rows[3].Description -eq "'=not-formula") 'CSV must neutralize formula prefixes in labels.'
    Assert-Test ($rows[0].PSObject.Properties.Name -notcontains 'Output') 'The CSV must not include raw diagnostic output.'
    $detail = @($txt | Where-Object Name -like '*_Detailed_*')[0]
    Assert-Test ((Get-Content -LiteralPath $detail.FullName -Raw) -match 'NATIVE EXIT CODE: 7') 'Detailed report should explain a nonzero native exit.'
    $firstBundle = @($txt + $csv | ForEach-Object Name)
    $ExportCsv = $false
    Assert-Test (New-Report) 'Repeated run should write an independent bundle.'
    $outputs = @(Get-ChildItem -LiteralPath $ReportDir -File)
    Assert-Test ($outputs.Count -eq 5) 'A no-CSV run must not overwrite or duplicate previous CSV.'
    Assert-Test (@($firstBundle | Where-Object { $_ -notin $outputs.Name }).Count -eq 0) 'Previous bundles must remain untouched.'
    Assert-Test (@(Get-ChildItem -LiteralPath $ReportDir -Force -Directory).Count -eq 0) 'No staging directories should remain after success.'

    # Test new opt-in structured formats on the same synthetic check ledger.
    $ReportDir = Join-Path $root 'structured'
    $ExportStructured = $true
    Assert-Test (New-Report) 'Structured reporting should save without prompting.'
    $files = @(Get-ChildItem -LiteralPath $ReportDir -File)
    Assert-Test ($files.Count -eq 5) 'Structured bundle must contain two text reports, CSV, JSON and HTML.'
    $jsonFile = @($files | Where-Object Extension -eq '.json')[0]
    $htmlFile = @($files | Where-Object Extension -eq '.html')[0]
    $csvFile = @($files | Where-Object Extension -eq '.csv')[0]
    $json = Get-Content -LiteralPath $jsonFile.FullName -Raw | ConvertFrom-Json
    $ledger = @(Import-Csv -LiteralPath $csvFile.FullName)
    Assert-Test ($json.Checks.Count -eq 4 -and $json.RunId -eq $ledger[0].RunId) 'Structured checks and CSV must share one run identifier.'
    Assert-Test ($json.Checks[3].NativeExitCode -eq 7) 'JSON must preserve native failures.'
    Assert-Test ((Get-Content -LiteralPath $htmlFile.FullName -Raw) -match 'Pacific Northwest Computers') 'HTML must include PNWC branding.'
    # Compare a real exporter fixture with a second, explicitly constructed
    # report. The comparator is a separate entry point; neither run launches
    # diagnostics. Match the exported labels, not array position.
    $compareScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'Compare-SystemTesterReports.ps1'
    $engine = (Get-Process -Id $PID).Path
    $comparisonPath = Join-Path $ReportDir 'comparison [fixture].json'
    $beforeHash = (Get-FileHash -LiteralPath $jsonFile.FullName -Algorithm SHA256).Hash
    $comparisonReport = Get-Content -LiteralPath $jsonFile.FullName -Raw | ConvertFrom-Json
    $comparisonReport.RunId = 'comparison-fixture-current'
    $comparisonReport.Checks[1].Status = 'SUCCESS'
    $comparisonReport.Checks[3].NativeExitCode = 8
    $comparisonReport.Checks = @($comparisonReport.Checks[3], $comparisonReport.Checks[2], $comparisonReport.Checks[1],
        [pscustomobject]@{ SchemaVersion=1; RunId=$comparisonReport.RunId; Tool='extra-fixture'; Description='New check'; Status='SKIPPED'; NativeExitCode=$null })
    foreach ($check in $comparisonReport.Checks) { $check.RunId = $comparisonReport.RunId }
    function Save-ComparisonFixture {
        $comparisonReport | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $comparisonPath -Encoding UTF8
    }
    function Invoke-ComparisonFixture {
        param([string]$CurrentPath)
        $ErrorActionPreference = 'Continue'
        $result = & $engine -NoProfile -NonInteractive -File $compareScript -Baseline $jsonFile.FullName -Current $CurrentPath 2>&1 | Out-String
        return @{ ExitCode = $LASTEXITCODE; Output = $result }
    }
    Save-ComparisonFixture
    $currentHash = (Get-FileHash -LiteralPath $comparisonPath -Algorithm SHA256).Hash
    $result = Invoke-ComparisonFixture $comparisonPath
    Assert-Test ($result.ExitCode -eq 0) 'Report comparison must succeed with valid saved reports.'
    $comparison = $result.Output | ConvertFrom-Json
    Assert-Test ($comparison.BaselineChecks -eq 4 -and $comparison.CurrentChecks -eq 4 -and
        $comparison.Counts.Changed -eq 2 -and $comparison.Counts.Unchanged -eq 1 -and
        $comparison.Counts.BaselineOnly -eq 1 -and $comparison.Counts.CurrentOnly -eq 1) 'Comparison must match exact label pairs, ignoring row order.'
    $omitted = @($comparison.Checks | Where-Object Change -eq 'BaselineOnly')[0]
    Assert-Test ($omitted.BaselineStatus -eq 'SKIPPED' -and $omitted.CurrentStatus -eq 'NOT_RECORDED') 'An omitted check is distinct from a skipped check.'
    $introduced = @($comparison.Checks | Where-Object Change -eq 'CurrentOnly')[0]
    Assert-Test ($introduced.BaselineStatus -eq 'NOT_RECORDED' -and $introduced.CurrentStatus -eq 'SKIPPED') 'A newly recorded skip is not inferred in the baseline.'
    $nativeChanged = @($comparison.Checks | Where-Object CurrentNativeExitCode -eq 8)[0]
    Assert-Test ($nativeChanged.Change -eq 'Changed' -and $nativeChanged.BaselineNativeExitCode -eq 7 -and
        $nativeChanged.BaselineStatus -eq 'FAILED' -and $nativeChanged.CurrentStatus -eq 'FAILED') 'Native exit change is visible even when execution status is unchanged.'
    Assert-Test ($beforeHash -eq (Get-FileHash -LiteralPath $jsonFile.FullName -Algorithm SHA256).Hash -and
        $currentHash -eq (Get-FileHash -LiteralPath $comparisonPath -Algorithm SHA256).Hash) 'Comparison must not modify either report.'
    Assert-Test ((Invoke-ComparisonFixture $jsonFile.FullName).ExitCode -eq 1) 'Reject the same run.'
    $originalChecks = $comparisonReport.Checks
    $comparisonReport.Checks = @($originalChecks + $originalChecks[0])
    Save-ComparisonFixture
    Assert-Test ((Invoke-ComparisonFixture $comparisonPath).ExitCode -eq 1) 'Reject duplicate check identity rather than guess a pair.'
    $comparisonReport.Checks = @($originalChecks[0])
    Save-ComparisonFixture
    $single = Invoke-ComparisonFixture $comparisonPath
    Assert-Test ($single.ExitCode -eq 0 -and ($single.Output | ConvertFrom-Json).CurrentChecks -eq 1) 'Accept a single check array.'
    $comparisonReport.Checks = @()
    Save-ComparisonFixture
    Assert-Test ((Invoke-ComparisonFixture $comparisonPath).ExitCode -eq 1) 'Reject empty reports.'
    $comparisonReport.Checks = $originalChecks
    $comparisonReport.Environment = 'WinPE'
    Save-ComparisonFixture
    Assert-Test ((Invoke-ComparisonFixture $comparisonPath).ExitCode -eq 1) 'Reject the different Recovery edition.'
    $comparisonReport.Environment = 'Full Windows'
    $comparisonReport.SchemaVersion = 2
    Save-ComparisonFixture
    Assert-Test ((Invoke-ComparisonFixture $comparisonPath).ExitCode -eq 1) 'Reject unsupported schemas.'
    $comparisonReport.SchemaVersion = 1
    $comparisonReport.Checks[0].Status = 'UNKNOWN'
    Save-ComparisonFixture
    Assert-Test ((Invoke-ComparisonFixture $comparisonPath).ExitCode -eq 1) 'Reject unsupported status values.'
    $comparisonReport.Checks[0].Status = 'FAILED'
    $comparisonReport.Checks[0].RunId = 'mismatched-row'
    Save-ComparisonFixture
    Assert-Test ((Invoke-ComparisonFixture $comparisonPath).ExitCode -eq 1) 'Reject rows from a different run.'
    [IO.File]::WriteAllText($comparisonPath, '{bad')
    Assert-Test ((Invoke-ComparisonFixture $comparisonPath).ExitCode -eq 1) 'Reject malformed JSON.'
    Remove-Item -LiteralPath $comparisonPath
    Assert-Test ((Invoke-ComparisonFixture $comparisonPath).ExitCode -eq 1) 'Reject missing report.'

    $ExportStructured = $false

    # Verify free-space thresholds in the saved summary, including decimal values.
    $savedStorageReportDir = $ReportDir
    $savedStorageResults = $script:TestResults
    $ReportDir = Join-Path $root 'storage summary'
    $script:TestResults = @(@{
        Tool='Storage-Overview'; Description='Storage information'; Status='SUCCESS'; Duration=100
        Output=@"
LOGICAL DRIVES:
C: - 100 GB total, 8.4 GB free (8.4%)
D: - 100 GB total, 50.5 GB free (50.5%)
E: - 100 GB total, 8 GB free (8%)
F: - 100 GB total, 10 GB free (10%)
G: - 100 GB total, 19.9 GB free (19.9%)
H: - 100 GB total, 20 GB free (20%)
I: - 100 GB total, 9.9 GB free (9.9%)
"@
    })
    $originalCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture
    try {
        # The writer uses PowerShell's invariant interpolation, even on comma-decimal hosts.
        [System.Threading.Thread]::CurrentThread.CurrentCulture = [cultureinfo]::GetCultureInfo('de-DE')
        Assert-Test (New-Report) 'Storage fixture should save without prompting.'
    } finally {
        [System.Threading.Thread]::CurrentThread.CurrentCulture = $originalCulture
    }
    $storageSummaryFile = @(Get-ChildItem -LiteralPath $ReportDir -Filter 'SystemTest_Clean_*.txt')[0]
    $storageSummary = Get-Content -LiteralPath $storageSummaryFile.FullName -Raw
    Assert-Test ($storageSummary -match 'CRITICAL: Drive C: has less than 10% free space') '8.4% free must be critical.'
    Assert-Test ($storageSummary -notmatch '(CRITICAL|WARNING): Drive D:') '50.5% free must not warn.'
    Assert-Test ($storageSummary -match 'CRITICAL: Drive E: has less than 10% free space') '8% free must still be critical.'
    Assert-Test ($storageSummary -match 'WARNING: Drive F: has less than 20% free space' -and $storageSummary -notmatch 'CRITICAL: Drive F:') '10% is warning, not critical.'
    Assert-Test ($storageSummary -match 'WARNING: Drive G: has less than 20% free space') '19.9% free must warn without rounding to 20.'
    Assert-Test ($storageSummary -notmatch '(CRITICAL|WARNING): Drive H:') '20% free must not warn.'
    Assert-Test ($storageSummary -match 'CRITICAL: Drive I: has less than 10% free space') '9.9% free must be critical without rounding to 10.'

    $ReportDir = $savedStorageReportDir
    $script:TestResults = $savedStorageResults

    $savedReportDir = $ReportDir
    $ReportDir = ''
    $CaseRoot = Join-Path $root 'cases'
    $CaseId = 'FIXTURE-REPORTS'
    Assert-Test (New-Report) 'Case mode saves reports without running diagnostics.'
    $caseDirectory = Join-Path $CaseRoot $CaseId
    $stageFiles = @(Get-ChildItem -LiteralPath (Join-Path $caseDirectory 'results') -Filter '*.json')
    $stage = Get-Content -LiteralPath $stageFiles[0].FullName -Raw | ConvertFrom-Json
    Assert-Test ($stageFiles.Count -eq 1 -and $stage.tool -eq 'SystemTester' -and $stage.status -eq 'Partial' -and $stage.exitCode -eq 10 -and $stage.nativeExitCode -eq 2) 'Case envelope records incomplete fixture diagnostics separately from established process exits.'
    Assert-Test ($stage.artifacts.Count -eq 2 -and $stage.artifacts[0] -like 'reports/*') 'Case reports are referenced by paths inside the case.'
    $CaseRoot = ''; $CaseId = ''
    $ReportDir = $savedReportDir

    # Parse recovery functions without running live provider queries.
    $recovery = Join-Path (Split-Path -Parent $PSScriptRoot) 'SystemTester-Recovery.ps1'
    $rt = $null; $re = $null
    $ra = [Management.Automation.Language.Parser]::ParseFile($recovery, [ref]$rt, [ref]$re)
    Assert-Test ($re.Count -eq 0) 'Recovery script must parse.'
    foreach ($name in @('Add-Inventory','Write-NewReport')) {
        $fn = @($ra.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $name })
        Assert-Test ($fn.Count -eq 1) "Expected one recovery helper: $name."
        . ([scriptblock]::Create($fn[0].Extent.Text))
    }
    $results = New-Object 'System.Collections.Generic.List[object]'
    Add-Inventory 'Unavailable fixture' { throw 'simulated provider failure' }
    Add-Inventory -EmptyIsValid 'Empty fixture' { }
    Add-Inventory 'Collected fixture' { [pscustomobject]@{ Value = 1 } }
    Assert-Test ($results[0].Status -eq 'Unavailable' -and $results[1].Status -eq 'NoItems' -and $results[2].Status -eq 'Collected') 'Recovery provider status distinguishes errors, valid empty results and collected observations.'
    $fixtureReport = Join-Path $root 'recovery.json'
    Write-NewReport $fixtureReport 'original'
    $rejected = $false
    try { Write-NewReport $fixtureReport 'replacement' } catch { $rejected = $true }
    Assert-Test ($rejected -and [IO.File]::ReadAllText($fixtureReport) -eq 'original') 'Recovery reports must not overwrite existing files.'

    # Induce publication failure on the second rename. The first output
    # must roll back and the pre-existing collided file must be left intact.
    $collision = Join-Path $ReportDir 'SystemTest_Detailed_collision.txt'
    [System.IO.File]::WriteAllText($collision, 'existing')
    $caught = $false
    try {
        Write-SystemTestReportBundle -Directory $ReportDir -RunId 'collision' -Summary @('clean') -Detail @('details') | Out-Null
    } catch { $caught = $true }
    Assert-Test $caught 'Publishing to a collided destination should fail.'
    Assert-Test (-not (Test-Path -LiteralPath (Join-Path $ReportDir 'SystemTest_Clean_collision.txt'))) 'Partial report bundle must be rolled back.'
    Assert-Test (([System.IO.File]::ReadAllText($collision)) -eq 'existing') 'Existing report must not be overwritten or deleted.'
    Assert-Test (@(Get-ChildItem -LiteralPath $ReportDir -Force -Directory).Count -eq 0) 'No stage should remain after the fixture failure.'

    $script:TestResults = @()
    Assert-Test (-not (New-Report)) 'No tests should not generate an all-clear report.'

    # Exercise the actual direct entry path safely. The fake executable is
    # used only for startup validation; the bad destination must stop first.
    $entryRoot = Join-Path $root 'entry'
    [void][System.IO.Directory]::CreateDirectory($entryRoot)
    $entry = Join-Path $entryRoot 'SystemTester.ps1'
    Copy-Item -LiteralPath $ScriptUnderTest -Destination $entry
    $engine = (Get-Process -Id $PID).Path
    $childOutput = & $engine -NoProfile -NonInteractive -File $entry -AutoRun 2>&1 | Out-String
    $code = $LASTEXITCODE
    Assert-Test ($code -eq 1 -and $childOutput -match 'Setup required' -and $childOutput -notmatch 'Read-Host') 'Direct non-interactive missing prerequisite should return exit 1 without prompting.'
    $startupTools = Join-Path $entryRoot 'Sysinternals'
    [void][System.IO.Directory]::CreateDirectory($startupTools)
    [System.IO.File]::WriteAllText((Join-Path $startupTools 'psinfo.exe'), 'validation ONLY: never executed')
    $badDir = Join-Path $entryRoot 'not a directory'
    [System.IO.File]::WriteAllText($badDir, 'existing file')
    $childOutput = & $engine -NoProfile -NonInteractive -File $entry -AutoRun -ReportDir $badDir 2>&1 | Out-String
    $code = $LASTEXITCODE
    Assert-Test ($code -eq 3 -and $childOutput -match 'Cannot use report destination' -and $childOutput -notmatch 'Read-Host|=== System Information ===') 'Invalid destination stops direct auto-run before checks and returns exit 3 without prompting.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "PASS: $script:Assertions reporting and auto-run assertions."

# The last native child intentionally exits nonzero; do not propagate its status.
exit 0

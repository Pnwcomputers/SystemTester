# Extra Test Tools regression test. Fixture folders only: no downloads, no
# network, no tool is started. Runs under Windows PowerShell 5.1 and PowerShell 7.
$ErrorActionPreference = 'Stop'
$ScriptUnderTest = Join-Path (Split-Path -Parent $PSScriptRoot) 'SystemTester.ps1'
$tokens = $null
$parseErrors = $null
[void][Management.Automation.Language.Parser]::ParseFile($ScriptUnderTest, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors -join "`n") }

. $ScriptUnderTest -AutoRun

$script:Assertions = 0
function Assert-Test {
    param([bool]$Condition, [string]$Because)
    if (-not $Condition) { throw "FAIL: $Because" }
    $script:Assertions++
}

# No network in this test: every fetch is answered from $script:FakeWeb.
$script:FakeWeb = @{}
function Get-WebText {
    param([string]$Url, [string]$Accept)
    if ($script:FakeWeb.ContainsKey($Url)) { return $script:FakeWeb[$Url] }
    return $null
}
# Browser-only entries open a page; record instead of starting a browser.
$script:Opened = @()
function Start-Process {
    param([Parameter(Position = 0)]$FilePath)
    $script:Opened += "$FilePath"
}

$fixtureParent = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Temp'
$root = Join-Path $fixtureParent ("systemtester-extratools-" + [guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($root)

try {
    # --- Catalog sanity ---------------------------------------------------------
    $keys = @($script:ExtraToolCatalog | ForEach-Object { $_.Key })
    Assert-Test ($keys.Count -eq (@($keys | Sort-Object -Unique)).Count) 'Catalog keys must be unique.'
    foreach ($t in $script:ExtraToolCatalog) {
        Assert-Test ([bool]$t.Exe) "$($t.Key) needs a main EXE."
        if ($t.Source -eq 'Direct') {
            $hasHash = ($t.Contains('Sha256') -and $t.Sha256) -or ($t.Contains('HashPage') -and $t.HashPage)
            Assert-Test $hasHash "$($t.Key) is a direct download and needs a pinned SHA-256 or a publisher hash page."
        }
    }
    Assert-Test ((Get-ExtraToolEntry -Key 'crystaldiskinfo').Signer -eq 'CN=CrystalMark Inc\.') 'CrystalDiskInfo must pin its verified publisher.'
    Assert-Test ($null -eq (Get-ExtraToolField -Entry (Get-ExtraToolEntry -Key 'Prime95') -Name 'Signer')) 'Unverified publishers must stay unset.'

    # --- Publisher hash page parsing ---------------------------------------------
    $hA = 'A' * 64; $hB = 'B' * 64; $hC = 'C' * 64
    $md5 = '1' * 32; $sha1 = '2' * 40
    $page = "BlueScreenView hashes. bluescreenview.zip MD5 $md5 SHA256 $hC " +
            "bluescreenview-x64.zip MD5 $md5 SHA1 $sha1 SHA256 $($hA.ToLower()) " +
            "BlueScreenView.exe (stored in bluescreenview-x64.zip) SHA256 $hB"
    Assert-Test ((Find-ExtraToolPublishedHash -Text $page -FileName 'bluescreenview-x64.zip') -eq $hA) 'Hash page: SHA-256 of the named zip, not the 32-bit zip or the stored EXE.'
    $page2 = "Download bluescreenview-x64.zip from the page. bluescreenview-x64.zip SHA256: $hA"
    Assert-Test ((Find-ExtraToolPublishedHash -Text $page2 -FileName 'bluescreenview-x64.zip') -eq $hA) 'A mention without a hash must not stop the search.'
    $page3 = "bluescreenview-x64.zip MD5 $md5 bluescreenview.zip SHA256 $hC"
    Assert-Test ($null -eq (Find-ExtraToolPublishedHash -Text $page3 -FileName 'bluescreenview-x64.zip')) "Another file's hash must never be used."

    $bsv = Get-ExtraToolEntry -Key 'BlueScreenView'
    $script:FakeWeb[$bsv.HashPage] = "<table><tr><td>bluescreenview-x64.zip</td><td>SHA256</td><td>$hA</td></tr></table>"
    $src = Resolve-ExtraToolSource -Entry $bsv
    Assert-Test ($src.Sha256 -eq $hA -and $src.HashSource -eq 'publisher hash page') 'BlueScreenView hash should come from the hash page.'
    $script:FakeWeb.Remove($bsv.HashPage)
    $src = Resolve-ExtraToolSource -Entry $bsv
    Assert-Test ($src.Ok -and $null -eq $src.Sha256) 'Unreachable hash page falls back to recording the hash only.'

    # --- Newer-version checks ----------------------------------------------------
    $cdi = Get-ExtraToolEntry -Key 'CrystalDiskInfo'
    $sfUrl = "https://sourceforge.net/projects/$($cdi.SourceForgeProject)/best_release.json"
    $script:FakeWeb[$sfUrl] = '{"release":{"filename":"/' + $cdi.Version + '/CrystalDiskInfo.zip"}}'
    $u = Get-ExtraToolUpdateInfo -Entry $cdi
    Assert-Test ($u.Checked -and -not $u.Newer) 'Same SourceForge version is up to date.'
    $script:FakeWeb[$sfUrl] = '{"release":{"filename":"/9.10.0/CrystalDiskInfo9_10_0.zip"}}'
    $u = Get-ExtraToolUpdateInfo -Entry $cdi
    Assert-Test ($u.Checked -and $u.Newer -and $u.Latest -eq '9.10.0') '9.10.0 is newer than 9.9.5 (version compare, not text compare).'
    $script:FakeWeb.Remove($sfUrl)
    $u = Get-ExtraToolUpdateInfo -Entry $cdi
    Assert-Test (-not $u.Checked -and -not $u.Newer) 'An unreachable feed is reported, not treated as newer.'

    $p95 = Get-ExtraToolEntry -Key 'Prime95'
    $script:FakeWeb['https://www.mersenne.org/download/'] = '<a href="x/p95v3019b20.win64.zip">'
    Assert-Test (-not (Get-ExtraToolUpdateInfo -Entry $p95).Newer) 'Same Prime95 build is up to date.'
    $script:FakeWeb['https://www.mersenne.org/download/'] = '<a href="x/p95v3020b3.win64.zip">'
    $u = Get-ExtraToolUpdateInfo -Entry $p95
    Assert-Test ($u.Checked -and $u.Newer) 'Prime95 30.20 build 3 is newer than 30.19 build 20.'
    $script:FakeWeb['https://www.mersenne.org/download/'] = '<a href="x/p95v3019b9.win64.zip">'
    Assert-Test (-not (Get-ExtraToolUpdateInfo -Entry $p95).Newer) 'An older build is not newer.'
    Assert-Test ((Get-ExtraToolUpdateInfo -Entry (Get-ExtraToolEntry -Key 'LibreHardwareMonitor')).Message -match 'newest') 'GitHub tools always fetch the newest release.'

    # --- Browser-only entries are not "installed" --------------------------------
    $tools = Join-Path $root 'Tools with spaces'
    $failed = Install-ExtraToolSet -Entries @((Get-ExtraToolEntry -Key 'CPUZ'), (Get-ExtraToolEntry -Key 'HWiNFO')) -ToolsRoot $tools
    Assert-Test ($failed -eq 0) 'Opening a download page is not a failure.'
    Assert-Test ($script:Opened.Count -eq 2) 'Both download pages should be opened.'
    Assert-Test ((Install-ExtraTool -Entry (Get-ExtraToolEntry -Key 'CPUZ') -ToolsRoot $tools) -eq 'PageOpened') 'Browser-only install reports PageOpened, not Installed.'
    Assert-Test ($null -eq (Get-ExtraToolExePath -Entry (Get-ExtraToolEntry -Key 'CPUZ') -ToolsRoot $tools)) 'An empty folder is not an installed tool.'

    # --- Re-verification from SOURCE.txt -----------------------------------------
    $bsvDir = Join-Path $tools 'BlueScreenView'
    [void][System.IO.Directory]::CreateDirectory($bsvDir)
    $bsvExe = Join-Path $bsvDir 'BlueScreenView.exe'
    [System.IO.File]::WriteAllText($bsvExe, 'fixture, not a real program')
    $exeHash = (Get-FileHash -LiteralPath $bsvExe -Algorithm SHA256).Hash
    Set-Content -LiteralPath (Join-Path $bsvDir 'SOURCE.txt') -Value @('Version    : 1.55', "EXE SHA-256: $exeHash") -Encoding ASCII

    $r = Test-ExtraToolInstall -Entry $bsv -ToolsRoot $tools
    Assert-Test ($r.State -eq 'OK' -and $r.HashState -eq 'matches SOURCE.txt' -and $r.Version -eq '1.55') 'Unchanged EXE with recorded hash verifies OK.'
    Assert-Test ((Test-ExtraToolVerification -ToolsRoot $tools) -eq 0) 'Verification finds no problem in an unchanged tool.'

    [System.IO.File]::AppendAllText($bsvExe, ' changed')
    $r = Test-ExtraToolInstall -Entry $bsv -ToolsRoot $tools
    Assert-Test ($r.State -eq 'Problem' -and $r.HashState -match 'CHANGED') 'A changed EXE must be flagged.'
    Assert-Test ((Test-ExtraToolVerification -ToolsRoot $tools) -eq 1) 'Option 4 companion counts the changed tool.'
    Assert-Test (-not (Start-ExtraTool -Entry $bsv -ToolsRoot $tools)) 'A changed EXE must not be started.'
    Assert-Test ($script:Opened.Count -eq 3) 'Nothing may be started for a tool that failed integrity.'

    Set-Content -LiteralPath (Join-Path $bsvDir 'SOURCE.txt') -Value @('Version    : 1.55') -Encoding ASCII
    $r = Test-ExtraToolInstall -Entry $bsv -ToolsRoot $tools
    Assert-Test ($r.State -eq 'OK' -and $r.HashState -match 'no EXE hash recorded') 'v3.2 installs without an EXE hash still run, with a note.'

    # A tool whose publisher signs its EXEs must not pass with an unsigned EXE.
    $cdiDir = Join-Path $tools 'CrystalDiskInfo'
    [void][System.IO.Directory]::CreateDirectory($cdiDir)
    $cdiExe = Join-Path $cdiDir 'DiskInfo64.exe'
    [System.IO.File]::WriteAllText($cdiExe, 'fixture, not signed')
    Set-Content -LiteralPath (Join-Path $cdiDir 'SOURCE.txt') -Value @("EXE SHA-256: $((Get-FileHash -LiteralPath $cdiExe -Algorithm SHA256).Hash)") -Encoding ASCII
    $sig = Test-ExtraToolSignature -Entry $cdi -Path $cdiExe -AtDownload
    Assert-Test (-not $sig.Ok) 'An unsigned or unverifiable EXE fails the download when the publisher is pinned.'
    $r = Test-ExtraToolInstall -Entry $cdi -ToolsRoot $tools
    if ($r.Signature -match '^not signed') {
        Assert-Test ($r.State -eq 'Problem') 'An unsigned EXE from a pinned publisher is a problem after download too.'
    }

    # --- Suite results and report ------------------------------------------------
    [System.IO.File]::AppendAllText($bsvExe, ' again')
    Set-Content -LiteralPath (Join-Path $bsvDir 'SOURCE.txt') -Value @("EXE SHA-256: $('0' * 64)") -Encoding ASCII
    $script:IsAdmin = $false
    $script:TestResults = @()
    Test-ExtraTools -ToolsRoot $tools
    $inv = $script:TestResults | Where-Object { $_.Tool -eq 'ExtraTools-Inventory' }
    $cdiRow = $script:TestResults | Where-Object { $_.Tool -eq 'ExtraTools-CrystalDiskInfo' }
    $bsvRow = $script:TestResults | Where-Object { $_.Tool -eq 'ExtraTools-BlueScreenView' }
    Assert-Test ($inv.Status -eq 'FAILED' -and $inv.Output -match 'Integrity problems: [12]') 'Inventory fails when a tool fails integrity.'
    Assert-Test ($inv.Output -match '\[--\] CPU-Z \(CPUID\): not downloaded') 'Missing tools are listed as not downloaded.'
    Assert-Test ($bsvRow.Status -eq 'FAILED' -and $bsvRow.Output -match 'integrity') 'A tool that fails integrity is not run for the report.'
    Assert-Test ($cdiRow.Status -in @('FAILED', 'SKIPPED')) 'CrystalDiskInfo fixture is never run.'
    Assert-Test ($script:Opened.Count -eq 3) 'Report checks never start a tool that is not ready.'

    $empty = Join-Path $root 'no tools'
    $script:TestResults = @()
    Test-ExtraTools -ToolsRoot $empty
    Assert-Test ((@($script:TestResults | Where-Object { $_.Tool -eq 'ExtraTools-Inventory' }))[0].Status -eq 'SUCCESS') 'No downloaded tools is not a failure.'
    Assert-Test ((@($script:TestResults | Where-Object { $_.Status -eq 'SKIPPED' })).Count -eq 2) 'Tools that are not downloaded are SKIPPED.'
    Assert-Test ((Get-SystemTestAutoRunExitCode -ReportSaved $true -Results $script:TestResults) -eq 0) 'Missing extra tools must not fail -AutoRun.'

    $script:TestResults = @(
        @{ Tool = 'ExtraTools-Inventory'; Description = 'x'; Status = 'FAILED'; Duration = 1
           Output = "Installed: 2 of 7`nIntegrity problems: 1`n  [OK] CrystalDiskInfo 9.9.5`n  [!!] BlueScreenView - changed`n`nGUI tools note" }
        @{ Tool = 'ExtraTools-CrystalDiskInfo'; Description = 'x'; Status = 'SUCCESS'; Duration = 1
           Output = "Disks flagged Caution/Bad: 1`nModel : Fixture SSD`nHealth Status : Caution (80 %)`n`n--- full report ---`nraw" }
        @{ Tool = 'ExtraTools-BlueScreenView'; Description = 'x'; Status = 'SUCCESS'; Duration = 1
           Output = "Crash dumps found: 2`nDrivers blamed: fixture.sys`n`n--- list ---" }
    )
    $ReportDir = Join-Path $root 'reports'
    Assert-Test (New-Report) 'Report with extra tool results should save.'
    $clean = Get-ChildItem -LiteralPath $ReportDir -Filter '*.txt' | Where-Object { $_.Name -notmatch 'Detailed' } | Select-Object -First 1
    $text = Get-Content -LiteralPath $clean.FullName -Raw
    Assert-Test ($text -match 'EXTRA TEST TOOLS:') 'Clean report needs an extra tools section.'
    Assert-Test ($text -match 'CrystalDiskInfo: Health Status : Caution') 'Clean report shows CrystalDiskInfo health.'
    Assert-Test ($text -match 'BlueScreenView: Crash dumps found: 2') 'Clean report shows the crash dump count.'
    Assert-Test ($text -notmatch 'GUI tools note') 'Only the inventory summary goes in the clean report.'
    Assert-Test ($text -match 'CrystalDiskInfo rates 1 drive') 'Caution drive adds a recommendation.'
    Assert-Test ($text -match '2 BSOD crash dump') 'Crash dumps add a recommendation.'
    Assert-Test ($text -match '1 downloaded extra test tool\(s\) failed integrity') 'Integrity problem adds a recommendation.'

    Write-Host "Extra tools regression passed: $script:Assertions assertions" -ForegroundColor Green
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

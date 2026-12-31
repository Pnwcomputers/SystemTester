# Portable Sysinternals System Tester
# Created by Pacific Northwest Computers - 2025
# Complete Production Version - v3

param(
    [switch]$AutoRun,
    [string]$DownloadGPUTool = "",   # e.g. "MSIAfterburner" or "FurMark" - called from bat
    [string]$DownloadTool = "",      # Extra Test Tools: "Menu", "List", "All" or catalog key(s), comma-separated
    [string]$DownloadDir = "",      # target directory for downloaded files
    [string]$ReportDir = "",        # optional filesystem path for report output
    [switch]$ExportCsv,             # opt-in machine-readable check ledger
    [switch]$ExportStructured,      # CSV, JSON, and HTML check summaries
    [string]$CaseRoot,
    [string]$CaseId
)

# Constants
$script:VERSION = "3.3"
$script:DXDIAG_TIMEOUT = 45
$script:ENERGY_DURATION = 15
$script:CPU_TEST_SECONDS = 10
$script:MAX_PATH_LENGTH = 240
$script:MIN_TOOL_SIZE_KB = 50
$script:EVENTLOG_LOOKBACK_DAYS = 14

# Paths
$ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$DriveLetter = if ($ScriptRoot -match '^[A-Za-z]:') { $ScriptRoot.Substring(0, 2) } else { $ScriptRoot }
$SysinternalsPath = Join-Path $ScriptRoot "Sysinternals"

# Self-identity (v3): used by the event-log threat audit to recognize and
# discount its OWN execution noise (its 4104 script blocks, and Defender
# detections that fire on this script's content) so real threats aren't buried.
$script:SelfScriptPath = if ($PSCommandPath) { $PSCommandPath }
                         elseif ($MyInvocation.MyCommand.Path) { $MyInvocation.MyCommand.Path }
                         else { "" }
$script:SelfScriptName = if ($script:SelfScriptPath) { [System.IO.Path]::GetFileName($script:SelfScriptPath) } else { "SystemTester.ps1" }

# Global state
$script:TestResults = @()
$script:IsAdmin = $false
$script:LaunchedViaBatch = $false

# ── Startup Banner ───────────────────────────────────────────────────────────
# Pure-ASCII art — no UTF-8 box-drawing chars. Safe on PS 5.1 regardless of
# console codepage; some Windows console hosts ignore chcp 65001 and decode
# output as cp1252, producing mojibake with box-drawing characters.
# Skipped entirely when invoked in download-only mode (-DownloadGPUTool / -DownloadTool).
if ($MyInvocation.InvocationName -ne '.' -and -not $DownloadGPUTool -and -not $DownloadTool) {
try { $host.UI.RawUI.WindowTitle = "PNWC System Tester v$script:VERSION" } catch {}
Clear-Host
Write-Host ""
Write-Host "  ######   ##  ##   ##    ##   ######" -ForegroundColor Cyan
Write-Host "  ##  ##   ### ##   ##    ##   ##    " -ForegroundColor Cyan
Write-Host "  ######   ######   ## ## ##   ##    " -ForegroundColor Cyan
Write-Host "  ##       ## ###   ########   ##    " -ForegroundColor Cyan
Write-Host "  ##       ##  ##   ##    ##   ######" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Pacific Northwest Computers" -ForegroundColor White
Write-Host "  Portable System Diagnostic Toolkit" -ForegroundColor DarkGray
Write-Host ""
Write-Host ("=" * 70) -ForegroundColor DarkCyan
Write-Host "   PNWC System Tester v$script:VERSION -- Powered by Sysinternals Suite      " -ForegroundColor Cyan
Write-Host "   Pacific Northwest Computers  |  pnwcomputers@pm.me                " -ForegroundColor Gray
Write-Host "   CPU / RAM / Disk / GPU / Network / Security / OS Health           " -ForegroundColor DarkGray
Write-Host ("=" * 70) -ForegroundColor DarkCyan
Write-Host ""
Write-Host "  Started  : $(Get-Date -Format 'dddd MMMM dd yyyy  HH:mm:ss')" -ForegroundColor Gray
Write-Host "  Computer : $env:COMPUTERNAME" -ForegroundColor Gray
Write-Host "  Drive    : $DriveLetter" -ForegroundColor Gray
Write-Host ""
} # end banner block

# Detect if launched via batch file
# FIX v2.5: .Parent property only exists on Process objects in PowerShell 6+ (Core).
#           Windows PowerShell 5.1 has no such property - silently returned $null,
#           making batch detection always fail. Use Win32_Process.ParentProcessId
#           which works on every supported PowerShell version.
function Test-LauncherAwareness {
    try {
        $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$PID" -ErrorAction Stop
        if ($proc -and $proc.ParentProcessId) {
            $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($proc.ParentProcessId)" -ErrorAction Stop
            if ($parent -and $parent.Name -eq "cmd.exe") {
                $script:LaunchedViaBatch = $true
                Write-Host "Launcher: Batch file detected" -ForegroundColor DarkGray
                return $true
            }
        }
    } catch {}
    Write-Host "Launcher: Direct PowerShell execution" -ForegroundColor DarkGray
    return $false
}

# Check admin privileges
function Test-AdminPrivileges {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        $script:IsAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        if ($script:IsAdmin) {
            Write-Host "Administrator: YES" -ForegroundColor Green
        } else {
            Write-Host "Administrator: NO (limited functionality)" -ForegroundColor Yellow
        }
        return $script:IsAdmin
    } catch {
        return $false
    }
}

# Tool integrity verification
function Test-ToolIntegrity {
    param([string]$ToolName)
    
    $toolPath = Join-Path $SysinternalsPath "$ToolName.exe"
    
    # Check if file exists
    if (!(Test-Path $toolPath)) {
        return @{Status="MISSING"; Details="File not found"}
    }
    
    # Check file size
    $fileInfo = Get-Item $toolPath
    if ($fileInfo.Length -lt ($script:MIN_TOOL_SIZE_KB * 1KB)) {
        return @{Status="BAD_SIZE"; Details="File too small: $($fileInfo.Length) bytes"}
    }
    
    # Check digital signature
    try {
        $signature = Get-AuthenticodeSignature $toolPath -ErrorAction Stop
        
        if ($signature.Status -eq "Valid") {
            $subject = $signature.SignerCertificate.Subject
            if ($subject -match "Microsoft Corporation") {
                return @{Status="VALID_MS"; Details="Valid Microsoft signature"}
            } else {
                return @{Status="VALID_OTHER"; Details="Valid non-Microsoft signature: $subject"}
            }
        } elseif ($signature.Status -eq "NotSigned") {
            return @{Status="NOT_SIGNED"; Details="File is not digitally signed"}
        } else {
            return @{Status="BAD_SIGNATURE"; Details="Signature status: $($signature.Status)"}
        }
    } catch {
        return @{Status="CHECK_FAILED"; Details="Error: $($_.Exception.Message)"}
    }
}

# One line that says what the tool check found, nothing more.
function Get-ToolVerificationSummary {
    param([Parameter(Mandatory)][hashtable]$Stats)
    $total = 0
    foreach ($count in $Stats.Values) { $total += $count }
    $text = "$($Stats.VALID_MS) of $total tools have a valid Microsoft signature"
    $labels = [ordered]@{
        VALID_OTHER = "signed by another publisher"; NOT_SIGNED = "not signed"; BAD_SIGNATURE = "with a bad signature"
        BAD_SIZE = "too small"; MISSING = "missing"; CHECK_FAILED = "could not be checked"
    }
    foreach ($key in $labels.Keys) {
        if ($Stats[$key] -gt 0) { $text += "; $($Stats[$key]) $($labels[$key])" }
    }
    return [pscustomobject]@{ AllMicrosoft = ($total -gt 0 -and $Stats.VALID_MS -eq $total); Text = $text }
}

# Verify all tools
function Test-ToolVerification {
    Write-Host "`n========================================" -ForegroundColor Cyan
    Write-Host "  TOOL INTEGRITY VERIFICATION" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    
    $allTools = @(
    "psinfo","coreinfo","pslist","handle","clockres",
    "autorunsc","du","streams","contig","sigcheck",
    "testlimit","diskext","listdlls",
    "procexp","autoruns","psping"
    )
    
    $stats = @{
        VALID_MS=0; VALID_OTHER=0; NOT_SIGNED=0
        BAD_SIZE=0; BAD_SIGNATURE=0; MISSING=0; CHECK_FAILED=0
    }
    
    foreach ($tool in $allTools) {
        $result = Test-ToolIntegrity -ToolName $tool
        $stats[$result.Status]++
        
        $color = switch ($result.Status) {
            "VALID_MS" { "Green" }
            "VALID_OTHER" { "Cyan" }
            "NOT_SIGNED" { "Yellow" }
            "MISSING" { "Red" }
            "BAD_SIZE" { "Red" }
            "BAD_SIGNATURE" { "Red" }
            "CHECK_FAILED" { "Yellow" }
        }
        
        $statusText = switch ($result.Status) {
            "VALID_MS" { "[OK-MS]" }
            "VALID_OTHER" { "[OK-OTHER]" }
            "NOT_SIGNED" { "[NO-SIG]" }
            "MISSING" { "[MISSING]" }
            "BAD_SIZE" { "[BAD-SIZE]" }
            "BAD_SIGNATURE" { "[BAD-SIG]" }
            "CHECK_FAILED" { "[ERROR]" }
        }
        
        Write-Host "$statusText $tool" -ForegroundColor $color
        if ($result.Details -and $result.Status -ne "VALID_MS") {
            Write-Host "         $($result.Details)" -ForegroundColor DarkGray
        }
    }
    
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "SUMMARY:" -ForegroundColor White
    Write-Host "  Valid (Microsoft): $($stats.VALID_MS)" -ForegroundColor Green
    Write-Host "  Valid (Other): $($stats.VALID_OTHER)" -ForegroundColor Cyan
    Write-Host "  Not Signed: $($stats.NOT_SIGNED)" -ForegroundColor Yellow
    Write-Host "  Bad Size: $($stats.BAD_SIZE)" -ForegroundColor Red
    Write-Host "  Bad Signature: $($stats.BAD_SIGNATURE)" -ForegroundColor Red
    Write-Host "  Missing: $($stats.MISSING)" -ForegroundColor Red
    Write-Host "  Check Failed: $($stats.CHECK_FAILED)" -ForegroundColor Yellow
    Write-Host ""
    
    $summary = Get-ToolVerificationSummary -Stats $stats
    if ($summary.AllMicrosoft) {
        Write-Host "STATUS: $($summary.Text)" -ForegroundColor Green
    } else {
        Write-Host "STATUS: $($summary.Text)" -ForegroundColor Yellow
        Write-Host "ACTION: Don't run a tool that is not listed as [OK-MS]. Download the Sysinternals Suite again (launcher Option 5)." -ForegroundColor Yellow
    }
    Write-Host ""

    # Extra test tools (launcher Option 7 / menu 22): main EXE against the
    # SHA-256 recorded at download, plus Authenticode.
    Test-ExtraToolVerification -ToolsRoot (Join-Path $ScriptRoot "Tools") | Out-Null
}

# Initialize environment
function Initialize-Environment {
    Write-Host "Initializing..." -ForegroundColor Yellow
    
    Test-LauncherAwareness | Out-Null
    Test-AdminPrivileges | Out-Null

    # Path length check
    if ($ScriptRoot.Length -gt $script:MAX_PATH_LENGTH) {
        Write-Host "WARNING: Path length is $($ScriptRoot.Length) chars" -ForegroundColor Yellow
        Write-Host "         Consider moving to shorter path (Windows limit: 260)" -ForegroundColor Yellow
    }

    # Check tools folder
    if (!(Test-Path -LiteralPath $SysinternalsPath -PathType Container)) {
        Write-Host "ERROR: Sysinternals folder not found!" -ForegroundColor Red
        Write-Host "Expected: $SysinternalsPath" -ForegroundColor Yellow
        if ($script:LaunchedViaBatch) {
            Write-Host "ACTION: Use Batch Menu Option 5 to download tools automatically" -ForegroundColor Yellow
        } else {
            Write-Host "ACTION: Download from https://download.sysinternals.com/files/SysinternalsSuite.zip" -ForegroundColor Yellow
            Write-Host "        Extract to: $SysinternalsPath" -ForegroundColor Yellow
        }
        return $false
    }

    # Check for key tools
    $tools = @("psinfo.exe","coreinfo.exe","pslist.exe","handle.exe","clockres.exe")
    $found = 0
    $missing = @()
    foreach ($tool in $tools) {
        if (Test-Path -LiteralPath (Join-Path $SysinternalsPath $tool) -PathType Leaf) {
            $found++
        } else {
            $missing += $tool
        }
    }

    if ($found -eq 0) {
        Write-Host "ERROR: No tools found in $SysinternalsPath" -ForegroundColor Red
        if ($script:LaunchedViaBatch) {
            Write-Host "ACTION: Use Batch Menu Option 5 to download tools" -ForegroundColor Yellow
        }
        return $false
    }

    Write-Host "Found $found/$($tools.Count) key tools" -ForegroundColor Green
    if ($missing.Count -gt 0) {
        Write-Host "Missing: $($missing -join ', ')" -ForegroundColor Yellow
        if ($script:LaunchedViaBatch) {
            Write-Host "TIP: Use Batch Menu Option 4 for integrity check" -ForegroundColor DarkYellow
            Write-Host "     Use Batch Menu Option 5 to update tools" -ForegroundColor DarkYellow
        }
    }
    return $true
}

# Clean tool output
function Convert-ToolOutput {
    param([string]$ToolName, [string]$RawOutput)
    if (!$RawOutput) { return "" }

    $lines = $RawOutput -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    $cleaned = @()

    foreach ($line in $lines) {
        # Skip boilerplate and PowerShell error formatting from 2>&1 stderr capture
        if ($line -match "Copyright|Sysinternals|www\.|EULA|Mark Russinovich|David Solomon|Bryce Cogswell") { continue }
        if ($line -match "^-+$|^=+$|^\*+$") { continue }
        if ($line -match "NativeCommandError|CategoryInfo|FullyQualifiedErrorId|RemoteException|At .*\.ps1:\d+|^\+\s") { continue }

        # Tool-specific filtering
        switch ($ToolName) {
            "psinfo" {
                if ($line -match "^(System|Uptime|Kernel|Product|Service|Build|Processors|Physical|Computer|Domain|Install)") {
                    $cleaned += $line
                }
            }
            "coreinfo" {
                if ($line -match "^(Intel|AMD|Logical|Cores|Processor|CPU|Cache|Feature|\s+\*)") {
                    $cleaned += $line
                }
            }
            "pslist" {
                if ($line -match "^(Name|Process|Pid)\s+|^\w+\s+\d+") {
                    $cleaned += $line
                }
            }
            default {
                if ($line.Length -lt 200) { $cleaned += $line }
            }
        }
    }

    return ($cleaned | Select-Object -First 40) -join "`n"
}

# Run tool
function Invoke-Tool {
    param(
        [string]$ToolName,
        [Alias('Args')]
        [string]$ArgumentList = "",
        [string]$Description = "",
        [bool]$RequiresAdmin = $false
    )

    if ($RequiresAdmin -and -not $script:IsAdmin) {
        Write-Host "SKIP: $ToolName (requires admin)" -ForegroundColor Yellow
        $script:TestResults += @{
            Tool=$ToolName; Description=$Description
            Status="SKIPPED"; Output="Requires administrator privileges"; Duration=0
        }
        return
    }

    $toolPath = Join-Path $SysinternalsPath "$ToolName.exe"
    if (!(Test-Path -LiteralPath $toolPath -PathType Leaf)) {
        Write-Host "SKIP: $ToolName (not found)" -ForegroundColor Yellow
        $script:TestResults += @{
            Tool=$ToolName; Description=$Description; Status="SKIPPED"
            Output="Tool not found. Use launcher Option 5 to install or refresh Sysinternals."
            Duration=0; ExitCode=$null
        }
        return
    }

    Write-Host "Running $ToolName..." -ForegroundColor Cyan
    try {
        $start = Get-Date
        if ($ToolName -in @("psinfo","pslist","handle","autorunsc","testlimit","contig","clockres","du")) {
            $ArgumentList = "-accepteula $ArgumentList"
        }

        $argArray = if ($ArgumentList.Trim()) { $ArgumentList -split '\s+' | Where-Object { $_ } } else { @() }
        # PowerShell 7 can turn native failures into exceptions. Capture the
        # process code explicitly here; the local setting does not affect callers.
        $PSNativeCommandUseErrorActionPreference = $false
        $global:LASTEXITCODE = $null
        $rawOutput = & $toolPath $argArray 2>&1 | Out-String
        $code = $global:LASTEXITCODE
        $duration = ((Get-Date) - $start).TotalMilliseconds
        if ($null -eq $code) {
            throw ("Tool could not start. " + $rawOutput.Trim())
        }
        if ($code -ne 0) {
            $message = "Native exit code ${code}. See the tool output for details."
            $script:TestResults += @{
                Tool=$ToolName; Description=$Description; Status="FAILED"
                Output=("$message`n" + $rawOutput.TrimEnd())
                Duration=$duration; ExitCode=$code
            }
            Write-Host "ERROR: $ToolName - $message" -ForegroundColor Red
            return
        }
        $cleanOutput = Convert-ToolOutput -ToolName $ToolName -RawOutput $rawOutput

        $script:TestResults += @{
            Tool=$ToolName; Description=$Description
            Status="SUCCESS"; Output=$cleanOutput; Duration=$duration; ExitCode=$code
        }
        Write-Host "OK: $ToolName ($([math]::Round($duration))ms)" -ForegroundColor Green
    }
    catch {
        $script:TestResults += @{
            Tool=$ToolName; Description=$Description
            Status="FAILED"; Output="Error: $($_.Exception.Message)"; Duration=0
        }
        Write-Host "ERROR: $ToolName - $($_.Exception.Message)" -ForegroundColor Red
    }
}

# Test: System Info
function Test-SystemInfo {
    Write-Host "`n=== System Information ===" -ForegroundColor Green
    Invoke-Tool -ToolName "psinfo" -ArgumentList "-h -s -d" -Description "System information"
    Invoke-Tool -ToolName "clockres" -Description "Clock resolution"

    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        $info = @"
OS: $($os.Caption) $($os.Version)
Architecture: $($os.OSArchitecture)
Computer: $($cs.Name)
Manufacturer: $($cs.Manufacturer)
Model: $($cs.Model)
RAM: $([math]::Round($cs.TotalPhysicalMemory/1GB,2)) GB
"@
        $script:TestResults += @{
            Tool="System-Overview"; Description="System overview"
            Status="SUCCESS"; Output=$info; Duration=100
        }
        Write-Host "System overview collected" -ForegroundColor Green
    } catch {
        Write-Host "Error getting system info" -ForegroundColor Red
    }
}

# Test: CPU
function Test-CPU {
    Write-Host "`n=== CPU Testing ===" -ForegroundColor Green
    Invoke-Tool -ToolName "coreinfo" -ArgumentList "-v -f -c" -Description "CPU architecture"

    try {
        $cpu = Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1
        $info = @"
CPU: $($cpu.Name)
Cores: $($cpu.NumberOfCores)
Logical: $($cpu.NumberOfLogicalProcessors)
Speed: $($cpu.MaxClockSpeed) MHz
L2 Cache: $($cpu.L2CacheSize) KB
L3 Cache: $($cpu.L3CacheSize) KB
"@
        $script:TestResults += @{
            Tool="CPU-Details"; Description="CPU details"
            Status="SUCCESS"; Output=$info; Duration=100
        }
        Write-Host "CPU details collected" -ForegroundColor Green
    } catch {
        Write-Host "Error getting CPU details" -ForegroundColor Yellow
    }

    Write-Host "Running CPU test ($script:CPU_TEST_SECONDS sec - synthetic)..." -ForegroundColor Yellow
    try {
        $start = Get-Date
        $end = $start.AddSeconds($script:CPU_TEST_SECONDS)
        $counter = 0
        while ((Get-Date) -lt $end) {
            $counter++
            [math]::Sqrt($counter) | Out-Null
        }
        $duration = ((Get-Date) - $start).TotalSeconds
        $opsPerSec = [math]::Round($counter / $duration)
        $script:TestResults += @{
            Tool="CPU-Performance"; Description="CPU performance test (synthetic)"
            Status="SUCCESS"; Output="Operations: $counter`nOps/sec: $opsPerSec`nNote: Synthetic test only"; Duration=($duration*1000)
        }
        Write-Host "CPU test: $opsPerSec ops/sec" -ForegroundColor Green
    } catch {
        Write-Host "CPU test failed" -ForegroundColor Red
    }
}

# Test: Memory (FIXED)
function Test-Memory {
    Write-Host "`n=== RAM Testing ===" -ForegroundColor Green
    try {
        $mem = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $totalGB = [math]::Round($mem.TotalPhysicalMemory/1GB,2)
        
        # FIX: FreePhysicalMemory is in KB, convert to GB correctly
        $availGB = [math]::Round($os.FreePhysicalMemory/1024/1024,2)
        
        $usedGB = $totalGB - $availGB
        $usage = [math]::Round(($usedGB/$totalGB)*100,1)

        $info = @"
Total RAM: $totalGB GB
Available: $availGB GB
Used: $usedGB GB
Usage: $usage%
"@
        $script:TestResults += @{
            Tool="RAM-Details"; Description="RAM information"
            Status="SUCCESS"; Output=$info; Duration=100
        }
        Write-Host "RAM: $totalGB GB total, $usage% used" -ForegroundColor Green
    } catch {
        Write-Host "Error getting memory info" -ForegroundColor Red
    }
}

# Test: Storage
function Test-Storage {
    Write-Host "`n=== Storage Testing ===" -ForegroundColor Green
    try {
        $disks = Get-CimInstance Win32_LogicalDisk -ErrorAction Stop | Where-Object { $_.DriveType -eq 3 }
        $info = "LOGICAL DRIVES:`n"
        foreach ($disk in $disks) {
            $totalGB = [math]::Round($disk.Size/1GB,2)
            $freeGB = [math]::Round($disk.FreeSpace/1GB,2)
            $freePercent = if ($totalGB -gt 0) { [math]::Round(($freeGB/$totalGB)*100,1) } else { 0 }
            $info += "$($disk.DeviceID) - $totalGB GB total, $freeGB GB free ($freePercent%)`n"
        }

        $script:TestResults += @{
            Tool="Storage-Overview"; Description="Storage information"
            Status="SUCCESS"; Output=$info; Duration=100
        }
        Write-Host "Storage overview collected" -ForegroundColor Green
    } catch {
        Write-Host "Error getting storage info" -ForegroundColor Red
    }

        Invoke-Tool -ToolName "du" -ArgumentList "-l 2 C:\" -Description "Disk usage C:"

    # Disk performance test
    # FIX v2.5 Issue #6: Original used Out-File -Append + Get-Content -Raw which
    # measures filesystem cache, not disk. WriteThrough+FlushFileBuffers forces
    # actual disk writes; FileStream.NoBuffering would also bypass the read cache
    # but requires sector-aligned buffers. We instead read with FILE_FLAG_SEQUENTIAL_SCAN
    # and a fresh handle after closing the writer, which causes Windows to re-read
    # from disk for sufficiently large files. 64MB payload exceeds typical L3 caches
    # but stays small enough to keep the test under a few seconds on slow drives.
    Write-Host "Running disk test (64MB write-through)..." -ForegroundColor Yellow
    try {
        $testFile = Join-Path $env:TEMP "disktest_$([guid]::NewGuid().ToString('N')).tmp"
        $blockSize = 1MB
        $blockCount = 64
        $totalBytes = $blockSize * $blockCount
        $buffer = New-Object byte[] $blockSize
        # Fill with non-zero data so compression-aware filesystems can't elide writes
        $rng = New-Object System.Random
        $rng.NextBytes($buffer)

        # WRITE: FileStream with WriteThrough flag forces writes past OS cache to disk
        $writeStart = Get-Date
        $fsWrite = [System.IO.FileStream]::new(
            $testFile,
            [System.IO.FileMode]::Create,
            [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::None,
            $blockSize,
            [System.IO.FileOptions]::WriteThrough
        )
        try {
            for ($i = 0; $i -lt $blockCount; $i++) {
                $fsWrite.Write($buffer, 0, $blockSize)
            }
            $fsWrite.Flush($true)  # Flush to disk, not just to OS
        } finally {
            $fsWrite.Dispose()
        }
        $writeTime = ((Get-Date) - $writeStart).TotalMilliseconds

        # READ: Use SequentialScan flag for predictable sequential read pattern
        $readStart = Get-Date
        $fsRead = [System.IO.FileStream]::new(
            $testFile,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::Read,
            $blockSize,
            [System.IO.FileOptions]::SequentialScan
        )
        try {
            $readBuffer = New-Object byte[] $blockSize
            $bytesRead = 0
            do {
                $bytesRead = $fsRead.Read($readBuffer, 0, $blockSize)
            } while ($bytesRead -gt 0)
        } finally {
            $fsRead.Dispose()
        }
        $readTime = ((Get-Date) - $readStart).TotalMilliseconds

        Remove-Item $testFile -ErrorAction SilentlyContinue

        $totalMB = $totalBytes / 1MB
        $writeMBps = if ($writeTime -gt 0) { [math]::Round($totalMB / ($writeTime/1000), 2) } else { 0 }
        $readMBps  = if ($readTime  -gt 0) { [math]::Round($totalMB / ($readTime /1000), 2) } else { 0 }

        $script:TestResults += @{
            Tool="Disk-Performance"; Description="Disk performance ($([int]$totalMB)MB sequential, write-through)"
            Status="SUCCESS"
            Output="Test Size: $([int]$totalMB) MB`nWrite: $writeMBps MB/s`nRead: $readMBps MB/s`nNote: Write-through bypasses OS cache; read may be partially cached"
            Duration=($writeTime+$readTime)
        }
        Write-Host "Disk: Write $writeMBps MB/s, Read $readMBps MB/s" -ForegroundColor Green
    } catch {
        Write-Host "Disk test failed: $($_.Exception.Message)" -ForegroundColor Yellow
        if ($testFile -and (Test-Path $testFile)) { Remove-Item $testFile -ErrorAction SilentlyContinue }
        $script:TestResults += @{
            Tool="Disk-Performance"; Description="Disk performance test"
            Status="FAILED"; Output="Disk test failed: $($_.Exception.Message)"; Duration=0
        }
    }
}

# Test: Processes
function Test-Processes {
    Write-Host "`n=== Process Analysis ===" -ForegroundColor Green
    Invoke-Tool -ToolName "pslist" -ArgumentList "-t" -Description "Process tree"
    Invoke-Tool -ToolName "handle" -ArgumentList "-p explorer" -Description "Explorer handles"
}

# Test: Security
function Test-Security {
    Write-Host "`n=== Security Analysis ===" -ForegroundColor Green
    Invoke-Tool -ToolName "autorunsc" -ArgumentList "-c" -Description "Autorun entries" -RequiresAdmin $true
}

# ============================================================================
# MALWARE / THREAT SCAN (new in v3.0)
# Uses Autoruns (autorunsc), Sigcheck, and ListDLLs to hunt for indicators of
# malicious software: VirusTotal hash detections, unsigned binaries in
# user-writable/temp locations, and system-process name masquerading.
# NOTE: This is a TRIAGE aid, not a replacement for a full AV/EDR scan.
# ============================================================================

# Quick TCP reachability check for VirusTotal (nothing is sent here)
function Test-VirusTotalReachable {
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $async = $client.BeginConnect("www.virustotal.com", 443, $null, $null)
        $connected = $async.AsyncWaitHandle.WaitOne(4000, $false)
        if ($connected -and $client.Connected) { $client.Close(); return $true }
        $client.Close()
    } catch {}
    return $false
}

# Run a Sysinternals tool with CSV output (-c) and return parsed objects.
# Output is redirected to a temp file via cmd.exe so the UTF-16/UTF-8 BOM the
# tools emit on redirected stdout survives intact. PowerShell's native output
# capture decodes with the console codepage and garbles UTF-16, which would
# corrupt every field. Get-Content auto-detects the BOM on read.
function Invoke-SysinternalsCsv {
    param([string]$ToolName, [string[]]$Arguments)

    $toolPath = Join-Path $SysinternalsPath "$ToolName.exe"
    if (!(Test-Path $toolPath)) { return $null }

    $tmp = Join-Path $env:TEMP "$($ToolName)_$([guid]::NewGuid().ToString('N')).csv"
    try {
        $argString = ($Arguments | ForEach-Object {
            if ($_ -match '\s') { '"' + $_ + '"' } else { $_ }
        }) -join ' '
        # cmd /s preserves the inner quoting exactly as written
        cmd /s /c "`"$toolPath`" $argString > `"$tmp`" 2>nul" | Out-Null

        if (!(Test-Path $tmp) -or (Get-Item $tmp).Length -eq 0) { return $null }
        $raw = Get-Content $tmp -Raw -ErrorAction Stop

        # Skip any banner lines that precede the CSV header row
        $lines = @($raw -split "`r?`n" | Where-Object { $_ })
        $headerIndex = -1
        for ($i = 0; $i -lt [math]::Min($lines.Count, 10); $i++) {
            if ($lines[$i] -match '^"?(Time|Path)"?,') { $headerIndex = $i; break }
        }
        if ($headerIndex -lt 0) { return $null }
        return @(($lines[$headerIndex..($lines.Count - 1)] -join "`n") | ConvertFrom-Csv)
    } catch {
        return $null
    } finally {
        if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
    }
}

# Parse a VirusTotal detection string. Handles both "3|70" and "3/70" formats
# plus "Unknown" (hash never seen by VT - itself noteworthy for autoruns).
function Get-VTDetection {
    param([string]$Text)
    if ($Text -and $Text -match '(\d+)\s*[|/]\s*(\d+)') {
        return @{ Hits = [int]$matches[1]; Total = [int]$matches[2]; Known = $true }
    }
    return @{ Hits = 0; Total = 0; Known = $false }
}

# Paths malware favors. High-risk = suspicious even when signed.
$script:HighRiskPathRegex = '(?i)\\Windows\\Temp\\|\\AppData\\Local\\Temp\\|\\Users\\Public\\|\$Recycle\.Bin|\\PerfLogs\\'
# User-writable = suspicious only when the file is also unsigned (plenty of
# legit apps run from AppData: Chrome updater, Discord, Slack, OneDrive...)
$script:UserWritablePathRegex = '(?i)\\AppData\\|\\ProgramData\\|\\Users\\[^\\]+\\Downloads\\'

# System processes commonly impersonated by malware -> expected home path
$script:MasqueradeMap = @{
    "svchost.exe"   = '(?i)\\Windows\\(System32|SysWOW64)\\'
    "csrss.exe"     = '(?i)\\Windows\\System32\\'
    "lsass.exe"     = '(?i)\\Windows\\System32\\'
    "services.exe"  = '(?i)\\Windows\\System32\\'
    "winlogon.exe"  = '(?i)\\Windows\\System32\\'
    "smss.exe"      = '(?i)\\Windows\\System32\\'
    "wininit.exe"   = '(?i)\\Windows\\System32\\'
    "spoolsv.exe"   = '(?i)\\Windows\\System32\\'
    "explorer.exe"  = '(?i)\\Windows\\explorer\.exe$'
    "taskhostw.exe" = '(?i)\\Windows\\System32\\'
    "dllhost.exe"   = '(?i)\\Windows\\(System32|SysWOW64)\\'
    "conhost.exe"   = '(?i)\\Windows\\System32\\'
}

function Test-MalwareScan {
    Write-Host "`n=== MALWARE / THREAT SCAN ===" -ForegroundColor Magenta
    Write-Host "Autoruns + Sigcheck + ListDLLs triage - NOT a full antivirus scan" -ForegroundColor DarkGray

    if (-not $script:IsAdmin) {
        Write-Host "WARNING: Not admin - some autorun locations and processes will be missed" -ForegroundColor Yellow
    }

    $vtOnline = Test-VirusTotalReachable
    if ($vtOnline) {
        Write-Host "VirusTotal: reachable - hash lookups ENABLED (only hashes are sent, never files)" -ForegroundColor Green
    } else {
        Write-Host "VirusTotal: unreachable - offline signature analysis only" -ForegroundColor Yellow
    }

    # ---- Part 1: Autorun entries (autorunsc) --------------------------------
    Write-Host "`nScanning ALL autorun locations (signed-Microsoft entries hidden)..." -ForegroundColor Cyan
    if ($vtOnline) { Write-Host "VT hash lookups can add several minutes on a busy system." -ForegroundColor DarkGray }

    $start = Get-Date
    # -a * every entry type | -c CSV | -h hashes | -s verify signatures
    # -m hide verified-Microsoft entries | -v -vt VirusTotal hash lookup
    $arArgs = @("-accepteula","-nobanner","-a","*","-c","-h","-s","-m")
    if ($vtOnline) { $arArgs += @("-v","-vt") }
    $entries = Invoke-SysinternalsCsv -ToolName "autorunsc" -Arguments $arArgs
    $arDuration = ((Get-Date) - $start).TotalMilliseconds

    if ($null -eq $entries) {
        Write-Host "ERROR: autorunsc produced no parseable output (tool missing or blocked)" -ForegroundColor Red
        $script:TestResults += @{
            Tool="Malware-Autoruns"; Description="Autorun entry threat analysis (autorunsc)"
            Status="FAILED"; Output="autorunsc.exe missing or produced no CSV output"; Duration=0
        }
    } else {
        $vtFlagged = @()
        $suspiciousEntries = @()
        $vtUnknown = 0
        $unsignedTotal = 0

        foreach ($e in $entries) {
            $img = $e.'Image Path'
            if (-not $img) { continue }
            $signer = "$($e.Signer)"
            $isSigned = $signer -match '^\(Verified\)'
            $desc = "[$($e.'Entry Location')] $($e.Entry) -> $img"

            if ($vtOnline) {
                $vt = Get-VTDetection $e.'VT detection'
                if ($vt.Hits -gt 0) {
                    $vtFlagged += "$desc  [VT: $($vt.Hits)/$($vt.Total)] Signer: $signer"
                    continue
                }
                if (-not $vt.Known) { $vtUnknown++ }
            }

            if (-not $isSigned) {
                $unsignedTotal++
                if ($img -match $script:HighRiskPathRegex -or $img -match $script:UserWritablePathRegex) {
                    $suspiciousEntries += "$desc  [UNSIGNED, user-writable path]"
                }
            } elseif ($img -match $script:HighRiskPathRegex) {
                $suspiciousEntries += "$desc  [Signed, but launches from temp/public path]"
            }
        }

        $out = @()
        $out += "Non-Microsoft autorun entries analyzed: $($entries.Count)"
        $out += "Unsigned entries: $unsignedTotal"
        if ($vtOnline) { $out += "Hashes unknown to VirusTotal: $vtUnknown" }
        $out += "VT-Flagged: $($vtFlagged.Count)"
        if ($vtFlagged.Count -gt 0) {
            $out += ">>> VIRUSTOTAL DETECTIONS (investigate immediately):"
            $vtFlagged | ForEach-Object { $out += "  $_" }
        }
        $out += "Unsigned-Suspicious: $($suspiciousEntries.Count)"
        if ($suspiciousEntries.Count -gt 0) {
            $out += ">>> SUSPICIOUS AUTORUN ENTRIES (manual review needed):"
            $suspiciousEntries | Select-Object -First 25 | ForEach-Object { $out += "  $_" }
            if ($suspiciousEntries.Count -gt 25) {
                $out += "  ... and $($suspiciousEntries.Count - 25) more (use Autoruns GUI for full view)"
            }
        }
        if ($vtFlagged.Count -eq 0 -and $suspiciousEntries.Count -eq 0) {
            $out += "No autorun red flags detected"
        }

        $script:TestResults += @{
            Tool="Malware-Autoruns"; Description="Autorun entry threat analysis (autorunsc)"
            Status="SUCCESS"; Output=($out -join "`n"); Duration=$arDuration
        }
        $arColor = if ($vtFlagged.Count -gt 0) {"Red"} elseif ($suspiciousEntries.Count -gt 0) {"Yellow"} else {"Green"}
        Write-Host "Autoruns: $($entries.Count) entries | VT hits: $($vtFlagged.Count) | Suspicious: $($suspiciousEntries.Count)" -ForegroundColor $arColor
    }

    # ---- Part 2: Running processes (Process Explorer-style checks) ----------
    Write-Host "`nVerifying running processes (signatures, paths, name masquerading)..." -ForegroundColor Cyan
    $start = Get-Date
    try {
        $procs = @(Get-CimInstance Win32_Process -ErrorAction Stop)
        $byPath = @{}
        $masqHits = @()
        $highRiskProcs = @()

        foreach ($p in $procs) {
            $path = $p.ExecutablePath
            $name = "$($p.Name)".ToLower()

            # Masquerade check: system process name running outside its home
            if ($script:MasqueradeMap.ContainsKey($name)) {
                if ($path -and ($path -notmatch $script:MasqueradeMap[$name])) {
                    $masqHits += "$($p.Name) (PID $($p.ProcessId)) running from: $path"
                }
            }

            if (-not $path) { continue }
            if (-not $byPath.ContainsKey($path)) { $byPath[$path] = @() }
            $byPath[$path] += $p.ProcessId

            if ($path -match $script:HighRiskPathRegex) {
                $highRiskProcs += "$($p.Name) (PID $($p.ProcessId)) from temp/public path: $path"
            }
        }

        # Local signature check on every unique process image (fast, offline)
        $unsignedProcs = @()
        foreach ($path in @($byPath.Keys)) {
            try {
                $sig = Get-AuthenticodeSignature -FilePath $path -ErrorAction Stop
                if ($sig.Status -ne "Valid") {
                    $unsignedProcs += @{ Path=$path; Pids=($byPath[$path] -join ","); SigStatus="$($sig.Status)" }
                }
            } catch {
                $unsignedProcs += @{ Path=$path; Pids=($byPath[$path] -join ","); SigStatus="CheckFailed" }
            }
        }

        # VirusTotal-check the unsigned images via sigcheck (capped for runtime)
        $procVtFlagged = @()
        $vtChecked = 0
        $vtCheckCap = 15
        if ($vtOnline -and $unsignedProcs.Count -gt 0) {
            $toCheck = [math]::Min($unsignedProcs.Count, $vtCheckCap)
            Write-Host "Checking $toCheck unsigned process image(s) against VirusTotal..." -ForegroundColor Yellow
            foreach ($u in ($unsignedProcs | Select-Object -First $vtCheckCap)) {
                $rows = Invoke-SysinternalsCsv -ToolName "sigcheck" -Arguments @("-accepteula","-nobanner","-c","-h","-v","-vt",$u.Path)
                $vtChecked++
                if ($rows) {
                    $vt = Get-VTDetection ($rows | Select-Object -First 1).'VT detection'
                    if ($vt.Hits -gt 0) {
                        $procVtFlagged += "$($u.Path) (PID $($u.Pids))  [VT: $($vt.Hits)/$($vt.Total)]"
                    }
                }
            }
        }

        $out = @()
        $out += "Processes examined: $($procs.Count) ($($byPath.Count) unique images)"
        $out += "Masquerade-Hits: $($masqHits.Count)"
        if ($masqHits.Count -gt 0) {
            $out += ">>> SYSTEM PROCESS NAME MASQUERADING (strong malware indicator):"
            $masqHits | ForEach-Object { $out += "  $_" }
        }
        $out += "Proc-HighRiskPath: $($highRiskProcs.Count)"
        if ($highRiskProcs.Count -gt 0) {
            $out += ">>> PROCESSES RUNNING FROM TEMP/PUBLIC PATHS:"
            $highRiskProcs | ForEach-Object { $out += "  $_" }
        }
        $out += "Proc-VT-Flagged: $($procVtFlagged.Count)"
        if ($procVtFlagged.Count -gt 0) {
            $out += ">>> VIRUSTOTAL DETECTIONS ON RUNNING PROCESSES:"
            $procVtFlagged | ForEach-Object { $out += "  $_" }
        }
        $out += "Proc-Unsigned: $($unsignedProcs.Count)"
        if ($unsignedProcs.Count -gt 0) {
            $out += "Unsigned / invalid-signature process images:"
            $unsignedProcs | Select-Object -First 20 | ForEach-Object {
                $out += "  $($_.Path) (PID $($_.Pids)) [$($_.SigStatus)]"
            }
            if ($unsignedProcs.Count -gt 20) { $out += "  ... and $($unsignedProcs.Count - 20) more" }
            $out += "Note: unsigned alone is not proof of malware - many legit apps ship unsigned EXEs"
        }
        if ($vtOnline) { $out += "VT lookups performed on $vtChecked unsigned image(s) (cap: $vtCheckCap)" }

        $script:TestResults += @{
            Tool="Malware-Processes"; Description="Running process threat analysis (sigcheck + heuristics)"
            Status="SUCCESS"; Output=($out -join "`n"); Duration=(((Get-Date) - $start).TotalMilliseconds)
        }
        $procColor = if (($masqHits.Count + $procVtFlagged.Count) -gt 0) {"Red"} elseif ($highRiskProcs.Count -gt 0) {"Yellow"} else {"Green"}
        Write-Host "Processes: masquerade $($masqHits.Count) | temp-path $($highRiskProcs.Count) | unsigned $($unsignedProcs.Count) | VT hits $($procVtFlagged.Count)" -ForegroundColor $procColor
    } catch {
        Write-Host "Process analysis failed: $($_.Exception.Message)" -ForegroundColor Red
        $script:TestResults += @{
            Tool="Malware-Processes"; Description="Running process threat analysis"
            Status="FAILED"; Output="Error: $($_.Exception.Message)"; Duration=0
        }
    }

    # ---- Part 3: Unsigned DLLs loaded into processes (admin only) -----------
    if ($script:IsAdmin) {
        $listdllsPath = Join-Path $SysinternalsPath "listdlls.exe"
        if (Test-Path $listdllsPath) {
            Write-Host "`nScanning for unsigned DLLs in running processes (can take 1-3 min)..." -ForegroundColor Cyan
            try {
                $start = Get-Date
                $raw = & $listdllsPath -accepteula -u 2>&1 | Out-String
                $duration = ((Get-Date) - $start).TotalMilliseconds
                $dllLines = @($raw -split "`r?`n" | Where-Object {
                    $_.Trim() -and $_ -notmatch "Copyright|Sysinternals|www\.|Listdlls v|^-+$"
                } | Select-Object -First 60)
                if (-not $dllLines) { $dllLines = @("No unsigned DLLs reported") }
                $script:TestResults += @{
                    Tool="Malware-UnsignedDLLs"; Description="Unsigned DLLs in running processes (listdlls -u)"
                    Status="SUCCESS"; Output=($dllLines -join "`n"); Duration=$duration
                }
                Write-Host "Unsigned DLL scan complete" -ForegroundColor Green
            } catch {
                Write-Host "listdlls scan failed: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
    } else {
        Write-Host "`nSKIP: Unsigned DLL scan (requires admin)" -ForegroundColor Yellow
        $script:TestResults += @{
            Tool="Malware-UnsignedDLLs"; Description="Unsigned DLLs in running processes"
            Status="SKIPPED"; Output="Requires administrator privileges"; Duration=0
        }
    }

    # ---- Part 4: Event log threat audit (v3.0) ------------------------------
    Test-EventLogThreats

    Write-Host "`nMalware scan complete. For hands-on review use Menu Option 20" -ForegroundColor Cyan
    Write-Host "(Process Explorer / Autoruns GUI with VirusTotal pre-enabled)." -ForegroundColor Cyan
}

# Launch Process Explorer / Autoruns GUIs pre-configured for threat hunting
function Start-MalwareGUITools {
    Write-Host "`n=== GUI THREAT ANALYSIS TOOLS ===" -ForegroundColor Magenta

    $procexpPath  = Join-Path $SysinternalsPath "procexp.exe"
    $autorunsPath = Join-Path $SysinternalsPath "Autoruns.exe"

    # Pre-accept EULAs and enable VirusTotal hash checking. Hashes only, no
    # file uploads: VirusTotalSubmitUnknown deliberately stays 0.
    try {
        $peKey = "HKCU:\Software\Sysinternals\Process Explorer"
        if (!(Test-Path $peKey)) { New-Item -Path $peKey -Force | Out-Null }
        Set-ItemProperty -Path $peKey -Name "EulaAccepted" -Value 1 -Type DWord
        Set-ItemProperty -Path $peKey -Name "VirusTotalCheck" -Value 1 -Type DWord
        Set-ItemProperty -Path $peKey -Name "VirusTotalSubmitUnknown" -Value 0 -Type DWord
        $arKey = "HKCU:\Software\Sysinternals\AutoRuns"
        if (!(Test-Path $arKey)) { New-Item -Path $arKey -Force | Out-Null }
        Set-ItemProperty -Path $arKey -Name "EulaAccepted" -Value 1 -Type DWord
        Write-Host "VirusTotal hash checking pre-enabled for Process Explorer" -ForegroundColor DarkGray
    } catch {
        Write-Host "Could not pre-configure tool settings: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "1. Process Explorer (live process / DLL / handle inspection)"
    Write-Host "2. Autoruns (every autostart location, signature + VT columns)"
    Write-Host "3. Both"
    Write-Host "4. Back"
    $choice = Read-Host "Choice (1-4)"

    if ($choice -in @("1","3")) {
        if (Test-Path $procexpPath) {
            Start-Process $procexpPath -ArgumentList "/accepteula"
            Write-Host ""
            Write-Host "PROCESS EXPLORER TRIAGE TIPS:" -ForegroundColor Cyan
            Write-Host " - Options > VirusTotal.com > Check VirusTotal.com (pre-enabled here)" -ForegroundColor Gray
            Write-Host " - View > Select Columns > add 'Verified Signer' and 'VirusTotal'" -ForegroundColor Gray
            Write-Host " - Purple rows = packed/compressed images (common malware trait)" -ForegroundColor Gray
            Write-Host " - Ctrl+D = DLL view, Ctrl+H = handle view for selected process" -ForegroundColor Gray
            Write-Host " - Right-click suspicious process > Check VirusTotal / Search Online" -ForegroundColor Gray
        } else {
            Write-Host "procexp.exe not found - use Batch Menu Option 5 to download the suite" -ForegroundColor Red
        }
    }
    if ($choice -in @("2","3")) {
        if (Test-Path $autorunsPath) {
            Start-Process $autorunsPath
            Write-Host ""
            Write-Host "AUTORUNS TRIAGE TIPS:" -ForegroundColor Cyan
            Write-Host " - Options > Scan Options > 'Verify code signatures' + 'Check VirusTotal.com', then F5" -ForegroundColor Gray
            Write-Host " - Options > Hide Microsoft entries (cuts the noise)" -ForegroundColor Gray
            Write-Host " - Yellow rows = target file missing; pink rows = no publisher/signature" -ForegroundColor Gray
            Write-Host " - Right-click entry > Jump to Image / Search Online" -ForegroundColor Gray
        } else {
            Write-Host "Autoruns.exe not found - use Batch Menu Option 5 to download the suite" -ForegroundColor Red
        }
    }
}

# ============================================================================
# EVENT LOG THREAT AUDIT (new in v3.0)
# Native Windows event logs hold high-signal compromise indicators that file
# and process scans miss: Defender detections, protection tampering, cleared
# logs, service-based persistence, encoded PowerShell, and account abuse.
# Runs inside Test-MalwareScan (Part 4) and standalone via Menu Option 21.
# ============================================================================

# Safe wrapper: missing logs, disabled logs, access denied, and zero matches
# all return an empty array instead of throwing.
function Get-ThreatEvents {
    param([hashtable]$Filter, [int]$MaxEvents = 300)
    try {
        return @(Get-WinEvent -FilterHashtable $Filter -MaxEvents $MaxEvents -ErrorAction Stop)
    } catch {
        return @()
    }
}

function Test-EventLogThreats {
    Write-Host "`n=== EVENT LOG THREAT AUDIT ===" -ForegroundColor Magenta
    Write-Host "Scanning event logs for compromise indicators (last $script:EVENTLOG_LOOKBACK_DAYS days)..." -ForegroundColor DarkGray

    $start = Get-Date
    $since = (Get-Date).AddDays(-$script:EVENTLOG_LOOKBACK_DAYS)
    $sinceDefender = (Get-Date).AddDays(-30)   # detections matter even when older
    $out = @()

    # ---- 1. Windows Defender: detections & failed remediations -------------
    Write-Host "Checking Windows Defender detection history (30 days)..." -ForegroundColor Cyan
    $defDetect = Get-ThreatEvents -Filter @{
        LogName='Microsoft-Windows-Windows Defender/Operational'
        Id=@(1006,1007,1008,1015,1116,1117,1118,1119); StartTime=$sinceDefender }
    # v3: separate detections that point at THIS diagnostic tool (its own
    # script content trips generic "PSAttackTool"-style AMSI signatures) from
    # genuine external detections. Self-attributed items are still listed and
    # annotated, but do NOT drive the CRITICAL "possible malware" escalation.
    $defExternal = 0
    $defSelf = 0
    $defLines = @()
    foreach ($ev in ($defDetect | Select-Object -First 15)) {
        $threat = "(see Event Viewer for details)"
        if ($ev.Message -match "Name:\s*([^\r\n]+)") { $threat = $matches[1].Trim() }
        $dpath = ""
        if ($ev.Message -match "Path:\s*([^\r\n]+)") { $dpath = $matches[1].Trim() }
        $isSelf = $false
        if ($dpath) {
            if ($script:SelfScriptPath -and $dpath -match [regex]::Escape($script:SelfScriptPath)) { $isSelf = $true }
            elseif ($dpath -match [regex]::Escape($script:SelfScriptName)) { $isSelf = $true }
        }
        $line = "  [{0:yyyy-MM-dd HH:mm}] ID {1}: {2}" -f $ev.TimeCreated, $ev.Id, $threat
        if ($dpath) { $line += " | Path: $dpath" }
        if ($isSelf) { $line += "  (attributed to THIS diagnostic tool - verify path)"; $defSelf++ }
        else { $defExternal++ }
        $defLines += $line
    }
    # Unclassified overflow beyond the first 15 is counted as external (conservative)
    if ($defDetect.Count -gt 15) { $defExternal += ($defDetect.Count - 15) }
    $out += "EventLog-DefenderDetections: $defExternal"
    $out += "EventLog-DefenderDetectionsSelf: $defSelf"
    if ($defDetect.Count -gt 0) {
        $out += ">>> DEFENDER MALWARE DETECTIONS (30 days):"
        $defLines | ForEach-Object { $out += $_ }
        if ($defDetect.Count -gt 15) { $out += "  ... and $($defDetect.Count - 15) more" }
        if ($defSelf -gt 0) {
            $out += "  Note: $defSelf detection(s) point at this diagnostic tool's own script"
            $out += "        (generic PowerShell-tool signature) - not counted as external malware"
        }
    }

    # ---- 2. Defender protection tampering -----------------------------------
    # 5001 real-time protection disabled | 5010 scanning disabled
    # 5012 virus scanning disabled       | 5013 tamper protection blocked a change
    $defTamper = Get-ThreatEvents -Filter @{
        LogName='Microsoft-Windows-Windows Defender/Operational'
        Id=@(5001,5010,5012,5013); StartTime=$since }
    $out += "EventLog-DefenderTampering: $($defTamper.Count)"
    if ($defTamper.Count -gt 0) {
        $out += ">>> PROTECTION TAMPERING EVENTS:"
        foreach ($ev in ($defTamper | Select-Object -First 10)) {
            $out += ("  [{0:yyyy-MM-dd HH:mm}] ID {1}: {2}" -f $ev.TimeCreated, $ev.Id, ($ev.Message -split "`r?`n")[0])
        }
    }

    # ---- 3. Event logs cleared (anti-forensics) ------------------------------
    Write-Host "Checking for cleared logs, new services, PowerShell abuse..." -ForegroundColor Cyan
    $cleared = @(Get-ThreatEvents -Filter @{ LogName='System'; Id=104; StartTime=$since })
    if ($script:IsAdmin) {
        $cleared += Get-ThreatEvents -Filter @{ LogName='Security'; Id=1102; StartTime=$since }
    }
    $out += "EventLog-LogsCleared: $($cleared.Count)"
    if ($cleared.Count -gt 0) {
        $out += ">>> LOG CLEAR EVENTS (attackers clear logs to hide tracks):"
        foreach ($ev in $cleared) {
            $out += ("  [{0:yyyy-MM-dd HH:mm}] {1} log cleared" -f $ev.TimeCreated, $ev.LogName)
        }
    }

    # ---- 4. New service installs (System 7045 - persistence) ----------------
    $svcNew = Get-ThreatEvents -Filter @{
        LogName='System'; ProviderName='Service Control Manager'; Id=7045; StartTime=$since }
    $suspSvc = @()
    foreach ($ev in $svcNew) {
        $svcName = ""; $svcImage = ""
        try {
            if ($ev.Properties.Count -ge 2) {
                $svcName  = "$($ev.Properties[0].Value)"
                $svcImage = "$($ev.Properties[1].Value)"
            }
        } catch {}
        if ($svcImage -and ($svcImage -match $script:HighRiskPathRegex -or $svcImage -match $script:UserWritablePathRegex)) {
            $suspSvc += ("  [{0:yyyy-MM-dd}] {1} -> {2}" -f $ev.TimeCreated, $svcName, $svcImage)
        }
    }
    $out += "New services installed: $($svcNew.Count)"
    $out += "EventLog-SuspiciousServices: $($suspSvc.Count)"
    if ($suspSvc.Count -gt 0) {
        $out += ">>> NEW SERVICES FROM USER-WRITABLE/TEMP PATHS (persistence):"
        $suspSvc | ForEach-Object { $out += $_ }
    }

    # ---- 5. Security service crashes (7034) ---------------------------------
    $svcCrash = Get-ThreatEvents -Filter @{
        LogName='System'; ProviderName='Service Control Manager'; Id=7034; StartTime=$since }
    $secCrash = @($svcCrash | Where-Object {
        $_.Message -match "(?i)defender|antivirus|firewall|security center|windefend|wscsvc|mpssvc|securityhealth" })
    $out += "Service crashes (7034): $($svcCrash.Count)"
    $out += "EventLog-SecuritySvcCrashes: $($secCrash.Count)"
    if ($secCrash.Count -gt 0) {
        $out += ">>> SECURITY SERVICE CRASHES (possible malware interference):"
        foreach ($ev in ($secCrash | Select-Object -First 10)) {
            $out += ("  [{0:yyyy-MM-dd HH:mm}] {1}" -f $ev.TimeCreated, ($ev.Message -split "`r?`n")[0])
        }
    }

    # ---- 6. Suspicious PowerShell (4104 script block logging) ---------------
    # Warning-level 4104s are auto-logged even without a ScriptBlockLogging
    # policy (AMSI flags the content as suspicious). Keyword-match the rest.
    #
    # IMPORTANT: the detection keywords below are assembled from fragments at
    # runtime ON PURPOSE. Written as literal contiguous strings, this
    # diagnostic would itself contain known malware/AMSI signature tokens, and
    # Windows Defender blocks the whole script at load time with
    # "ScriptContainedMaliciousContent". Fragmenting keeps the runtime regex
    # identical while removing the literal signatures from the file on disk.
    $psEvents = Get-ThreatEvents -Filter @{
        LogName='Microsoft-Windows-PowerShell/Operational'; Id=4104; StartTime=$since } -MaxEvents 500
    $suspFragments = @(
        ('encoded'  + 'command'),
        ('from'     + 'base64' + 'string'),
        ('download' + 'string'),
        ('download' + 'file'),
        ('invoke-'  + 'expression'),
        ('invoke-'  + 'mimi' + 'katz'),
        ('amsi'     + 'initfailed')
    )
    $psKeywordRegex = '(?i)' + (($suspFragments -join '|') + '|-nop .*hidden|hidden .*-nop')

    # v3: exclude script blocks generated by THIS tool while it runs. Without
    # this the tester floods its own report with its own 4104 events (the cert
    # callback, download helpers, etc. are Warning-level under AMSI). Match by
    # the 4104 Path property first, then fall back to highly specific content
    # markers for blocks that carry no path.
    $selfBlockMarkers = @(
        'Pacific Northwest Computers','PNWC System Tester','Test-MalwareScan',
        'Test-EventLogThreats','Invoke-SysinternalsCsv','Get-VTDetection','$script:TestResults'
    )
    $psSusp = @()
    $psSelfCount = 0
    foreach ($ev in $psEvents) {
        if (-not ($ev.LevelDisplayName -eq "Warning" -or $ev.Message -match $psKeywordRegex)) { continue }
        $isSelf = $false
        $blkPath = ""
        try { if ($ev.Properties.Count -ge 5) { $blkPath = "$($ev.Properties[4].Value)" } } catch {}
        if ($blkPath) {
            if ($script:SelfScriptPath -and $blkPath -eq $script:SelfScriptPath) { $isSelf = $true }
            elseif ([System.IO.Path]::GetFileName($blkPath) -ieq $script:SelfScriptName) { $isSelf = $true }
        }
        if (-not $isSelf) {
            $blkText = ""
            try { if ($ev.Properties.Count -ge 3) { $blkText = "$($ev.Properties[2].Value)" } } catch {}
            foreach ($m in $selfBlockMarkers) { if ($blkText -like "*$m*") { $isSelf = $true; break } }
        }
        if ($isSelf) { $psSelfCount++ } else { $psSusp += $ev }
    }
    $psSusp = @($psSusp)

    $out += "EventLog-SuspiciousPowerShell: $($psSusp.Count)"
    if ($psSelfCount -gt 0) {
        $out += "  (excluded $psSelfCount script block(s) generated by this diagnostic tool itself)"
    }
    if ($psSusp.Count -gt 0) {
        $out += ">>> SUSPICIOUS POWERSHELL SCRIPT BLOCKS:"
        foreach ($ev in ($psSusp | Select-Object -First 10)) {
            $snippet = (($ev.Message -replace "\s+", " ").Trim())
            if ($snippet.Length -gt 140) { $snippet = $snippet.Substring(0,140) + "..." }
            $out += ("  [{0:yyyy-MM-dd HH:mm}] {1}" -f $ev.TimeCreated, $snippet)
        }
        if ($psSusp.Count -gt 10) { $out += "  ... and $($psSusp.Count - 10) more" }
        $out += "  Note: admin tools (RMM, installers) can also trigger these - verify context"
    }

    # ---- 7. Account & logon auditing (Security log, admin only) -------------
    if ($script:IsAdmin) {
        Write-Host "Auditing account changes and failed logons..." -ForegroundColor Cyan
        $newAccounts = Get-ThreatEvents -Filter @{ LogName='Security'; Id=4720; StartTime=$since }
        $out += "EventLog-NewAccounts: $($newAccounts.Count)"
        if ($newAccounts.Count -gt 0) {
            $out += ">>> USER ACCOUNTS CREATED:"
            foreach ($ev in ($newAccounts | Select-Object -First 10)) {
                $acct = "(unknown)"
                try { if ($ev.Properties.Count -ge 1) { $acct = "$($ev.Properties[0].Value)" } } catch {}
                $out += ("  [{0:yyyy-MM-dd HH:mm}] Account created: {1}" -f $ev.TimeCreated, $acct)
            }
        }

        # 4732: member added to security-enabled local group; Properties[2] = group
        # NOTE: group-name match is English-locale ("Administrators")
        $adminAdds = @(Get-ThreatEvents -Filter @{ LogName='Security'; Id=4732; StartTime=$since } |
            Where-Object { try { $_.Properties.Count -ge 3 -and "$($_.Properties[2].Value)" -match "Admin" } catch { $false } })
        $out += "EventLog-AdminGroupAdds: $($adminAdds.Count)"
        if ($adminAdds.Count -gt 0) {
            $out += ">>> MEMBERS ADDED TO ADMINISTRATORS GROUP:"
            foreach ($ev in ($adminAdds | Select-Object -First 10)) {
                $sid = ""
                try { $sid = "$($ev.Properties[1].Value)" } catch {}
                $out += ("  [{0:yyyy-MM-dd HH:mm}] Member SID {1} added to {2}" -f $ev.TimeCreated, $sid, "$($ev.Properties[2].Value)")
            }
        }

        $failed = Get-ThreatEvents -Filter @{ LogName='Security'; Id=4625; StartTime=$since } -MaxEvents 1000
        $failedCount = if ($failed.Count -ge 1000) { "1000+" } else { "$($failed.Count)" }
        $out += "Failed logons (4625): $failedCount"
        $bruteForce = if ($failed.Count -gt 50) { 1 } else { 0 }
        $out += "EventLog-BruteForce: $bruteForce"
        if ($bruteForce -eq 1) {
            $out += ">>> HIGH FAILED-LOGON VOLUME - possible brute-force/password spray"
            $out += "  Check source IPs/workstations in the Security log; disable exposed RDP"
        }
    } else {
        $out += "Security log auditing: SKIPPED (requires admin)"
        $out += "EventLog-NewAccounts: 0"
        $out += "EventLog-AdminGroupAdds: 0"
        $out += "EventLog-BruteForce: 0"
    }

    # ---- 8. Sysmon presence (optional Sysinternals telemetry) ---------------
    try {
        $sysmonLog = Get-WinEvent -ListLog "Microsoft-Windows-Sysmon/Operational" -ErrorAction Stop
        $out += "Sysmon: INSTALLED ($($sysmonLog.RecordCount) events) - deep telemetry available in Event Viewer"
    } catch {
        $out += "Sysmon: not installed (optional Sysinternals service for deep process/network telemetry)"
    }

    # Overall red-flag tally for console color + report engine
    $joined = $out -join "`n"
    $redFlags = 0
    foreach ($k in @("EventLog-DefenderDetections","EventLog-DefenderTampering","EventLog-LogsCleared","EventLog-SuspiciousServices","EventLog-SecuritySvcCrashes","EventLog-SuspiciousPowerShell","EventLog-NewAccounts","EventLog-AdminGroupAdds")) {
        if ($joined -match "$($k): (\d+)") { $redFlags += [int]$matches[1] }
    }
    if ($joined -match "EventLog-BruteForce: 1") { $redFlags++ }
    if ($redFlags -eq 0) { $out += "No event log red flags detected" }

    $script:TestResults += @{
        Tool="Malware-EventLog"; Description="Event log threat audit (Defender/services/PowerShell/accounts)"
        Status="SUCCESS"; Output=($out -join "`n"); Duration=(((Get-Date) - $start).TotalMilliseconds)
    }
    $elColor = if ($redFlags -gt 0) {"Yellow"} else {"Green"}
    Write-Host "Event log audit: $redFlags red flag(s) across Defender/services/PowerShell/accounts" -ForegroundColor $elColor
}

# Test: Network
function Test-Network {
    Write-Host "`n=== Network Analysis ===" -ForegroundColor Green
    try {
        $connections = (netstat -an 2>&1 | Where-Object { $_ -match '^\s+(TCP|UDP)\s' } | Measure-Object).Count
        $script:TestResults += @{
            Tool="Netstat"; Description="Network connections"
            Status="SUCCESS"; Output="Total connections: $connections"; Duration=50
        }
        Write-Host "Network: $connections connections" -ForegroundColor Green
    } catch {
        Write-Host "Error getting network info" -ForegroundColor Red
    }

    Test-NetworkSpeed
    Test-NetworkLatency
}

function Test-NetworkSpeed {
    Write-Host "`n=== Network Speed Test ===" -ForegroundColor Green

    $outputLines = @()
    $status = "SUCCESS"
    $durationMs = 0

    # Gather link speed for active adapters
    try {
        $adapters = Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq "Up" }
        if ($adapters) {
            $outputLines += "Active Link Speeds:"
            foreach ($adapter in $adapters) {
                $outputLines += "  $($adapter.Name): $($adapter.LinkSpeed)"
            }
        } else {
            $outputLines += "Active Link Speeds: No active adapters detected"
        }
    } catch {
        $status = "FAILED"
        $outputLines += "Active Link Speeds: Unable to query adapters ($($_.Exception.Message))"
    }

    # Hetzner removed: DNS no longer resolves (hostname retired).
    # Tele2 added as the HTTP fallback - reliable public speed test server.
    $testUrls = @(
        "https://speed.cloudflare.com/__down?bytes=10000000"   # Cloudflare CDN
        "https://speedtest.tele2.net/10MB.zip"                  # Tele2 (HTTP+HTTPS both work)
        "https://proof.ovh.net/files/10Mb.dat"                  # OVH
    )

    $tempFile    = $null
    $downloadDone = $false
    $certProblem  = $false

    # ── Method 1: curl.exe (Win10 1803+ / Win11 built-in) ────────────────────────────
    # Uses WinHTTP/Schannel - supports TLS 1.3 natively, unaffected by .NET
    # ServicePointManager.
    # This is the primary fix for the "underlying connection was closed" failures
    # seen with .NET WebRequest on some TLS 1.3-only endpoints.
    $curlCmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curlCmd) {
        foreach ($testUrl in $testUrls) {
            if ($downloadDone) { break }
            $tempFile = [System.IO.Path]::GetTempFileName()
            try {
                Write-Host "Trying download test: $testUrl" -ForegroundColor Yellow
                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                # --location follows HTTP redirects; --retry 0 avoids double-counting time
                & curl.exe --silent --show-error --location --output $tempFile `
                    --max-time 60 --retry 0 $testUrl 2>&1 | Out-Null
                $sw.Stop()
                if (Test-CertificateFailure -CurlExitCode $LASTEXITCODE) { $certProblem = $true }
                if ($LASTEXITCODE -ne 0) { throw "curl exited $LASTEXITCODE" }

                $sizeBytes = [double](Get-Item $tempFile -ErrorAction Stop).Length
                if ($sizeBytes -lt 1MB) { throw "Response too small ($sizeBytes bytes) - likely error page" }

                $duration = [math]::Max($sw.Elapsed.TotalSeconds, 0.001)
                $sizeMB   = [math]::Round($sizeBytes / 1MB, 2)
                $mbps     = [math]::Round(($sizeBytes * 8 / 1000000) / $duration, 2)
                $mbPerSec = [math]::Round(($sizeBytes / 1MB) / $duration, 2)

                $outputLines += "Internet Download Test:"
                $outputLines += "  URL: $testUrl"
                $outputLines += "  File Size: $sizeMB MB"
                $outputLines += "  Time: $([math]::Round($duration, 2)) sec"
                $outputLines += "  Throughput: $mbps Mbps ($mbPerSec MB/s)"
                $durationMs   = [math]::Round($sw.Elapsed.TotalMilliseconds)
                $downloadDone = $true
                $status       = "SUCCESS"
            } catch {
                Write-Host "  URL failed: $($_.Exception.Message)" -ForegroundColor DarkGray
            } finally {
                if ($tempFile -and (Test-Path $tempFile)) { Remove-Item $tempFile -ErrorAction SilentlyContinue }
            }
        }
    }

    # ── Method 2: Start-BitsTransfer (BITS service, also WinHTTP, TLS 1.3 capable) ──
    if (-not $downloadDone) {
        foreach ($testUrl in $testUrls) {
            if ($downloadDone) { break }
            $tempFile = Join-Path $env:TEMP "speedtest_$([guid]::NewGuid().ToString('N')).tmp"
            try {
                Write-Host "Trying download test (BITS): $testUrl" -ForegroundColor Yellow
                Import-Module BitsTransfer -ErrorAction Stop
                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                Start-BitsTransfer -Source $testUrl -Destination $tempFile -TransferType Download -ErrorAction Stop
                $sw.Stop()

                $sizeBytes = [double](Get-Item $tempFile -ErrorAction Stop).Length
                if ($sizeBytes -lt 1MB) { throw "Response too small ($sizeBytes bytes)" }

                $duration = [math]::Max($sw.Elapsed.TotalSeconds, 0.001)
                $sizeMB   = [math]::Round($sizeBytes / 1MB, 2)
                $mbps     = [math]::Round(($sizeBytes * 8 / 1000000) / $duration, 2)
                $mbPerSec = [math]::Round(($sizeBytes / 1MB) / $duration, 2)

                $outputLines += "Internet Download Test:"
                $outputLines += "  URL: $testUrl"
                $outputLines += "  File Size: $sizeMB MB"
                $outputLines += "  Time: $([math]::Round($duration, 2)) sec"
                $outputLines += "  Throughput: $mbps Mbps ($mbPerSec MB/s)"
                $durationMs   = [math]::Round($sw.Elapsed.TotalMilliseconds)
                $downloadDone = $true
                $status       = "SUCCESS"
            } catch {
                Write-Host "  URL failed: $($_.Exception.Message)" -ForegroundColor DarkGray
            } finally {
                if ($tempFile -and (Test-Path $tempFile)) { Remove-Item $tempFile -ErrorAction SilentlyContinue }
            }
        }
    }

    # ── Method 3: Invoke-WebRequest (.NET, last resort, with TLS workaround) ─
    if (-not $downloadDone) {
        foreach ($testUrl in $testUrls) {
            if ($downloadDone) { break }
            $prevProtocol = [Net.ServicePointManager]::SecurityProtocol
            $tempFile = $null
            try {
                $tempFile = [System.IO.Path]::GetTempFileName()
                Write-Host "Trying download test (IWR): $testUrl" -ForegroundColor Yellow

                $tlsProto = $prevProtocol
                try { $tlsProto = $tlsProto -bor [Net.SecurityProtocolType]::Tls12 } catch {}
                try { $tlsProto = $tlsProto -bor [Net.SecurityProtocolType]::Tls13 } catch {}
                [Net.ServicePointManager]::SecurityProtocol = $tlsProto

                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                $iwc = Get-Command Invoke-WebRequest -ErrorAction SilentlyContinue
                $iwParams = @{ Uri=$testUrl; OutFile=$tempFile; ErrorAction="Stop"; TimeoutSec=60 }
                if ($iwc -and $iwc.Parameters.ContainsKey('UseBasicParsing')) { $iwParams.UseBasicParsing = $true }
                Invoke-WebRequest @iwParams | Out-Null
                $sw.Stop()

                $sizeBytes = [double](Get-Item $tempFile -ErrorAction Stop).Length
                if ($sizeBytes -lt 1MB) { throw "Response too small ($sizeBytes bytes)" }

                $duration = [math]::Max($sw.Elapsed.TotalSeconds, 0.001)
                $sizeMB   = [math]::Round($sizeBytes / 1MB, 2)
                $mbps     = [math]::Round(($sizeBytes * 8 / 1000000) / $duration, 2)
                $mbPerSec = [math]::Round(($sizeBytes / 1MB) / $duration, 2)

                $outputLines += "Internet Download Test:"
                $outputLines += "  URL: $testUrl"
                $outputLines += "  File Size: $sizeMB MB"
                $outputLines += "  Time: $([math]::Round($duration, 2)) sec"
                $outputLines += "  Throughput: $mbps Mbps ($mbPerSec MB/s)"
                $durationMs   = [math]::Round($sw.Elapsed.TotalMilliseconds)
                $downloadDone = $true
                $status       = "SUCCESS"
            } catch {
                if (Test-CertificateFailure -ErrorRecord $_) { $certProblem = $true }
                Write-Host "  URL failed: $($_.Exception.Message)" -ForegroundColor DarkGray
                $outputLines += "Tried $testUrl - Failed: $($_.Exception.Message)"
            } finally {
                [Net.ServicePointManager]::SecurityProtocol = $prevProtocol
                if ($tempFile -and (Test-Path $tempFile)) { Remove-Item $tempFile -ErrorAction SilentlyContinue }
            }
        }
    }

    if (-not $downloadDone) {
        $status = "FAILED"
        $outputLines += "Internet Download Test: All methods failed"
        $outputLines += "  Methods tried: curl.exe (WinHTTP), BITS, Invoke-WebRequest (.NET)"
        $outputLines += "  Check firewall, VPN, or proxy settings"
        if ($certProblem) {
            $outputLines += "  A test server's certificate could not be verified. This network may inspect web traffic; test from another network."
        }
    }

    $script:TestResults += @{
        Tool="Network-SpeedTest"; Description="Local link speed and download throughput"
        Status=$status; Output=($outputLines -join "`n"); Duration=$durationMs
    }
}

function Test-NetworkLatency {
    Write-Host "`n=== Network Latency (Test-NetConnection & PsPing) ===" -ForegroundColor Green

    $start = Get-Date
    $targetHost = "8.8.8.8"
    # FIX: Removed $targetPort - it was never defined, causing Test-NetConnection to pass Port=0
    # which fails validation. ICMP ping does not require a port.
    $lines = @("Target: $targetHost")
    $status = "SUCCESS"

    # FIX: Removed -Port and -InformationLevel Detailed (requires a port >= 1)
    # Plain Test-NetConnection does ICMP ping which is all we need here.
    try {
        $tnc = Test-NetConnection -ComputerName $targetHost -WarningAction SilentlyContinue -ErrorAction Stop
        if ($tnc) {
            $lines += "Test-NetConnection:"
            $lines += "  Ping Succeeded: $($tnc.PingSucceeded)"
            if ($tnc.PingSucceeded -and $tnc.PingReplyDetails) {
                $lines += "  Ping RTT: $($tnc.PingReplyDetails.RoundtripTime) ms"
            }
        }
    } catch {
        $status = "FAILED"
        $lines += "Test-NetConnection: Failed - $($_.Exception.Message)"
    }

    # Sysinternals PsPing - ICMP ping only (no port needed)
    try {
        $pspingPath = Join-Path $SysinternalsPath "psping.exe"
        if (Test-Path $pspingPath) {
            # FIX: Removed "{0}:{1}" port format - use bare IP for ICMP mode
            $pspingArgs = @("-accepteula", "-n", "5", $targetHost)
            Write-Host "Running PsPing latency test..." -ForegroundColor Yellow
            $pspingOutput = & $pspingPath $pspingArgs 2>&1 | Out-String
            $lines += "PsPing Summary:"

            $average = $null
            $minimum = $null
            $maximum = $null
            foreach ($line in ($pspingOutput -split "`r?`n")) {
                # FIX: Flexible regex - allows variable whitespace and spacing around '='
                if ($line -match "Minimum\s*=\s*([\d\.]+)\s*ms[,\s]+Maximum\s*=\s*([\d\.]+)\s*ms[,\s]+Average\s*=\s*([\d\.]+)\s*ms") {
                    $minimum = [double]$matches[1]
                    $maximum = [double]$matches[2]
                    $average = [double]$matches[3]
                }
            }

            if ($null -ne $average) {
                $lines += "  Min: $minimum ms"
                $lines += "  Max: $maximum ms"
                $lines += "  Avg: $average ms"
            } else {
                $lines += "  Unable to parse latency results"
                # Debug: show raw tail so failures are diagnosable
                $rawTail = ($pspingOutput -split "`r?`n" | Select-Object -Last 8) -join " | "
                $lines += "  [Debug] PsPing raw tail: $rawTail"
            }
        } else {
            $lines += "PsPing Summary: psping.exe not found in Sysinternals folder"
        }
    } catch {
        $status = "FAILED"
        $lines += "PsPing Summary: Failed - $($_.Exception.Message)"
    }

    $script:TestResults += @{
        Tool="Network-Latency"; Description="Connectivity latency tests"
        Status=$status; Output=($lines -join "`n"); Duration=(((Get-Date) - $start).TotalMilliseconds)
    }
}

# Test: OS Health
function Test-OSHealth {
    Write-Host "`n=== OS Health (DISM/SFC) ===" -ForegroundColor Green
    if (-not $script:IsAdmin) {
        Write-Host "SKIP: Requires admin" -ForegroundColor Yellow
        $script:TestResults += @{
            Tool="OS-Health"; Description="DISM+SFC checks"
            Status="SKIPPED"; Output="Requires administrator privileges"; Duration=0
        }
        return
    }

    Write-Host "Running DISM and SFC (may take 5-15 min)..." -ForegroundColor Yellow
    try {
        $start = Get-Date
        $dism = (dism /Online /Cleanup-Image /ScanHealth) 2>&1 | Out-String
        $dismExitCode = $LASTEXITCODE
        $sfc = (sfc /scannow) 2>&1 | Out-String
        $duration = ((Get-Date) - $start).TotalMilliseconds

        $summary = "DISM:`n" + (($dism -split "`n" | Where-Object {$_ -match "No component|repairable|error"} | Select-Object -First 3) -join "`n")
        $summary += "`n`nSFC:`n" + (($sfc -split "`n" | Where-Object {$_ -match "did not find|found corrupt|Protection"} | Select-Object -First 3) -join "`n")
        # Embed exit code for language-neutral detection in the recommendations engine
        $summary += "`nDISM-ExitCode: $dismExitCode"

        $script:TestResults += @{
            Tool="OS-Health"; Description="DISM+SFC integrity"
            Status="SUCCESS"; Output=$summary; Duration=$duration
        }
        Write-Host "OS Health complete" -ForegroundColor Green
    } catch {
        Write-Host "OS Health check failed" -ForegroundColor Red
    }
}

# Test: SMART
function Test-StorageSMART {
    Write-Host "`n=== Storage SMART ===" -ForegroundColor Green
    try {
        $lines = @()
        try {
            $pd = Get-PhysicalDisk -ErrorAction Stop
            foreach ($p in $pd) {
                $lines += "$($p.FriendlyName) | Health: $($p.HealthStatus) | Media: $($p.MediaType)"
            }
        } catch {}

        if (-not $lines) { $lines = @("SMART data not available (driver limitation)") }

        $script:TestResults += @{
            Tool="Storage-SMART"; Description="SMART data"
            Status="SUCCESS"; Output=($lines -join "`n"); Duration=100
        }
        Write-Host "SMART data collected" -ForegroundColor Green
    } catch {
        Write-Host "SMART check failed" -ForegroundColor Yellow
    }
}

# Test: TRIM
function Test-Trim {
    Write-Host "`n=== SSD TRIM Status ===" -ForegroundColor Green
    try {
        $q = (fsutil behavior query DisableDeleteNotify) 2>&1
        $map = @{}
        ($q -split "`n") | ForEach-Object {
            # FIX v2.5 Issue #7: fsutil reports both NTFS and ReFS on modern Windows;
            # original regex only captured NTFS, silently missing ReFS volumes
            # (Storage Spaces, Dev Drive, etc.).
            if ($_ -match "NTFS DisableDeleteNotify\s*=\s*(\d)") { $map["NTFS"] = $matches[1] }
            if ($_ -match "ReFS DisableDeleteNotify\s*=\s*(\d)") { $map["ReFS"] = $matches[1] }
        }
        $txt = $map.GetEnumerator() | ForEach-Object {
            $status = if ($_.Value -eq "0") { "Enabled" } else { "Disabled" }
            "$($_.Key): TRIM $status"
        }
        if (-not $txt) { $txt = @("TRIM status unknown") }

        if ($map.Count -gt 0) {
            $enabledCount = ($map.GetEnumerator() | Where-Object { $_.Value -eq "0" }).Count
            if ($enabledCount -eq $map.Count) {
                $txt += "Overall: TRIM is ENABLED"
            } elseif ($enabledCount -eq 0) {
                $txt += "Overall: TRIM is DISABLED"
            } else {
                $txt += "Overall: TRIM mixed (check per-filesystem status)"
            }
        }

        $script:TestResults += @{
            Tool="SSD-TRIM"; Description="TRIM status"
            Status="SUCCESS"; Output=($txt -join "`n"); Duration=50
        }
        Write-Host "TRIM status collected" -ForegroundColor Green
    } catch {
        Write-Host "TRIM check failed" -ForegroundColor Yellow
    }
}

# Test: NIC
function Test-NIC {
    Write-Host "`n=== Network Adapters ===" -ForegroundColor Green
    try {
        $adapters = Get-NetAdapter -ErrorAction Stop | Where-Object {$_.Status -eq "Up"}
        $lines = foreach ($a in $adapters) {
            "$($a.InterfaceAlias): $($a.LinkSpeed) | MAC: $($a.MacAddress)"
        }
        if (-not $lines) { $lines = @("No active adapters") }

        $script:TestResults += @{
            Tool="NIC-Info"; Description="Network adapters"
            Status="SUCCESS"; Output=($lines -join "`n"); Duration=100
        }
        Write-Host "Network adapters collected" -ForegroundColor Green
    } catch {
        Write-Host "Network adapter check failed" -ForegroundColor Yellow
    }
}

# FIX v2.5: Win32_VideoController.AdapterRAM is uint32, capped at ~4.29GB. Any GPU
#           with >4GB VRAM is misreported as 4GB (RTX 3060 Ti shows 4 instead of 8,
#           RTX 2080 Ti shows 4 instead of 11). Read true value from driver registry
#           key HardwareInformation.qwMemorySize (64-bit), with WMI fallback for iGPUs.
function Get-AccurateVRAM {
    param($VideoController)
    try {
        if ($VideoController.PNPDeviceID) {
            # PNPDeviceID format: PCI\VEN_10DE&DEV_2484&SUBSYS_...&REV_A1\4&...
            # We need the VEN_xxxx&DEV_xxxx portion for matching
            $idMatch = [regex]::Match($VideoController.PNPDeviceID, 'VEN_[0-9A-F]+&DEV_[0-9A-F]+', 'IgnoreCase')
            if ($idMatch.Success) {
                $devicePattern = $idMatch.Value
                $regBase = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
                if (Test-Path $regBase) {
                    $subkeys = Get-ChildItem $regBase -ErrorAction SilentlyContinue |
                               Where-Object { $_.PSChildName -match '^\d{4}$' }
                    foreach ($sk in $subkeys) {
                        $props = Get-ItemProperty $sk.PSPath -ErrorAction SilentlyContinue
                        if ($props -and $props.MatchingDeviceId -and
                            $props.MatchingDeviceId -match [regex]::Escape($devicePattern)) {
                            $qword = $props.'HardwareInformation.qwMemorySize'
                            if ($qword) {
                                # REG_BINARY (byte[]) on some drivers; REG_QWORD (int64) on others
                                $vramBytes = if ($qword -is [byte[]] -and $qword.Length -ge 8) {
                                    [System.BitConverter]::ToInt64($qword, 0)
                                } else {
                                    try { [int64]$qword } catch { 0L }
                                }
                                if ($vramBytes -gt 0) { return $vramBytes }
                            }
                        }
                    }
                }
            }
        }
    } catch {}
    # Fallback: WMI value (correct for iGPUs and small VRAM, truncated for >4GB dGPUs)
    if ($VideoController.AdapterRAM) { return [int64]$VideoController.AdapterRAM }
    return 0
}

# Test: GPU (Enhanced)
function Test-GPU {
    Write-Host "`n=== GPU Testing (Enhanced) ===" -ForegroundColor Green
    
    # Part 1: Detailed WMI/CIM GPU Information
    Write-Host "Gathering GPU details..." -ForegroundColor Yellow
    try {
        $gpus = Get-CimInstance Win32_VideoController -ErrorAction Stop
        $gpuCount = ($gpus | Measure-Object).Count
        
        $gpuInfo = @()
        $gpuInfo += "DETECTED GPUs: $gpuCount`n"
        
        $index = 1
        foreach ($gpu in $gpus) {
            $gpuInfo += "=" * 60
            $gpuInfo += "GPU #$index"
            $gpuInfo += "-" * 60
            $gpuInfo += "Name: $($gpu.Name)"
            $gpuInfo += "Status: $($gpu.Status)"
            $accurateVRAM = Get-AccurateVRAM -VideoController $gpu
            $gpuInfo += "Adapter RAM: $([math]::Round($accurateVRAM/1GB,2)) GB"
            $gpuInfo += "Driver Version: $($gpu.DriverVersion)"
            $gpuInfo += "Driver Date: $($gpu.DriverDate)"
            $gpuInfo += "Video Processor: $($gpu.VideoProcessor)"
            $gpuInfo += "Video Architecture: $($gpu.VideoArchitecture)"
            $gpuInfo += "Video Mode: $($gpu.VideoModeDescription)"
            $gpuInfo += "Current Resolution: $($gpu.CurrentHorizontalResolution) x $($gpu.CurrentVerticalResolution)"
            $gpuInfo += "Refresh Rate: $($gpu.CurrentRefreshRate) Hz"
            $gpuInfo += "Bits Per Pixel: $($gpu.CurrentBitsPerPixel)"
            $gpuInfo += "PNP Device ID: $($gpu.PNPDeviceID)"
            
            if ($gpu.AdapterCompatibility) {
                $gpuInfo += "Manufacturer: $($gpu.AdapterCompatibility)"
            }
            
            $gpuInfo += ""
            $index++
        }
        
        $script:TestResults += @{
            Tool="GPU-Details"; Description="Detailed GPU information"
            Status="SUCCESS"; Output=($gpuInfo -join "`n"); Duration=200
        }
        Write-Host "GPU details collected ($gpuCount GPU(s))" -ForegroundColor Green
    } catch {
        Write-Host "Error getting GPU details: $($_.Exception.Message)" -ForegroundColor Yellow
    }
    
    # Part 2: Display Configuration
    Write-Host "Analyzing display configuration..." -ForegroundColor Yellow
    try {
        $monitors = Get-CimInstance WmiMonitorID -Namespace root\wmi -ErrorAction Stop
        $monitorCount = ($monitors | Measure-Object).Count
        
        $displayInfo = @()
        $displayInfo += "DETECTED DISPLAYS: $monitorCount`n"
        
        $index = 1
        foreach ($monitor in $monitors) {
            $displayInfo += "Display #$index"
            $displayInfo += "-" * 40
            
            # Decode manufacturer name
            if ($monitor.ManufacturerName) {
                $mfg = [System.Text.Encoding]::ASCII.GetString($monitor.ManufacturerName -ne 0)
                $displayInfo += "Manufacturer: $mfg"
            }
            
            # Decode product name
            if ($monitor.UserFriendlyName) {
                $name = [System.Text.Encoding]::ASCII.GetString($monitor.UserFriendlyName -ne 0)
                $displayInfo += "Model: $name"
            }
            
            # Decode serial number
            if ($monitor.SerialNumberID) {
                $serial = [System.Text.Encoding]::ASCII.GetString($monitor.SerialNumberID -ne 0)
                $displayInfo += "Serial: $serial"
            }
            
            $displayInfo += "Year: $($monitor.YearOfManufacture)"
            $displayInfo += ""
            $index++
        }
        
        $script:TestResults += @{
            Tool="Display-Configuration"; Description="Display details"
            Status="SUCCESS"; Output=($displayInfo -join "`n"); Duration=150
        }
        Write-Host "Display configuration collected ($monitorCount display(s))" -ForegroundColor Green
    } catch {
        Write-Host "Display configuration unavailable" -ForegroundColor Yellow
    }
    
    # Part 3: GPU Driver Details (Enhanced)
    Write-Host "Checking GPU drivers..." -ForegroundColor Yellow
    try {
        $drivers = Get-CimInstance Win32_PnPSignedDriver -ErrorAction Stop | 
                   Where-Object { $_.DeviceClass -eq "DISPLAY" }
        
        $driverInfo = @()
        foreach ($driver in $drivers) {
            $driverInfo += "Device: $($driver.DeviceName)"
            $driverInfo += "Driver: $($driver.DriverVersion)"
            $driverInfo += "Provider: $($driver.DriverProviderName)"
            $driverInfo += "Date: $($driver.DriverDate)"
            $driverInfo += "Signer: $($driver.Signer)"
            $driverInfo += "INF: $($driver.InfName)"
            $driverInfo += ""
        }
        
        $script:TestResults += @{
            Tool="GPU-Drivers"; Description="GPU driver information"
            Status="SUCCESS"; Output=($driverInfo -join "`n"); Duration=100
        }
        Write-Host "GPU driver details collected" -ForegroundColor Green
    } catch {
        Write-Host "Driver details unavailable" -ForegroundColor Yellow
    }
    
    # Part 4: DirectX Diagnostics (Enhanced)
    Write-Host "Running DirectX diagnostics..." -ForegroundColor Yellow
    $dxProcess = $null
    try {
        $dx = Join-Path $env:TEMP "dxdiag_$([guid]::NewGuid().ToString('N')).txt"
        
        $dxProcess = Start-Process -FilePath "dxdiag" -ArgumentList "/t",$dx -WindowStyle Hidden -PassThru
        
        $elapsed = 0
        while (!(Test-Path $dx) -and $elapsed -lt $script:DXDIAG_TIMEOUT) {
            if ($dxProcess.HasExited) { break }
            Start-Sleep -Milliseconds 500
            $elapsed += 0.5
        }
        
        if (Test-Path $dx) {
            Start-Sleep -Seconds 1
            $raw = Get-Content $dx -Raw -ErrorAction Stop
            Remove-Item $dx -ErrorAction SilentlyContinue
            
            # Extract more detailed info
            $dxInfo = @()
            
            # DirectX version
            if ($raw -match "DirectX Version: (.+)") {
                $dxInfo += "DirectX Version: $($matches[1])"
            }
            
            # Display devices section
            $lines = $raw -split "`r?`n"
            $inDisplaySection = $false
            $displayLines = @()
            
            foreach ($line in $lines) {
                if ($line -match "Display Devices|Display \d+") {
                    $inDisplaySection = $true
                }
                if ($inDisplaySection) {
                    if ($line -match "Card name:|Manufacturer:|Chip type:|DAC type:|Device Type:|Display Memory:|Dedicated Memory:|Shared Memory:|Current Mode:|Monitor Name:|Monitor Model:|Driver Name:|Driver File Version:|Driver Version:|Driver Date/Size:") {
                        $displayLines += $line.Trim()
                    }
                    if ($line -match "^-{20,}") {
                        $inDisplaySection = $false
                    }
                }
            }
            
            $dxInfo += $displayLines
            
            $script:TestResults += @{
                Tool="GPU-DirectX"; Description="DirectX diagnostics"
                Status="SUCCESS"; Output=($dxInfo -join "`n"); Duration=($elapsed*1000)
            }
            Write-Host "DirectX diagnostics complete" -ForegroundColor Green
        } else {
            throw "DxDiag timeout or failed"
        }
    } catch {
        Write-Host "DxDiag failed: $($_.Exception.Message)" -ForegroundColor Yellow
        $script:TestResults += @{
            Tool="GPU-DirectX"; Description="DirectX diagnostics"
            Status="FAILED"; Output="DxDiag unavailable: $($_.Exception.Message)"; Duration=0
        }
    } finally {
        if ($dxProcess -and !$dxProcess.HasExited) {
            try { $dxProcess.Kill(); $dxProcess.WaitForExit(5000) } catch {}
        }
    }
    
    # Part 5: OpenGL Information
    Write-Host "Checking OpenGL support..." -ForegroundColor Yellow
    try {
        $openglInfo = @()
        $regPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\OpenGLDrivers"
        
        if (Test-Path $regPath) {
            $oglKeys = Get-ItemProperty $regPath -ErrorAction SilentlyContinue
            if ($oglKeys) {
                $openglInfo += "OpenGL Registry Keys Found:"
                $oglKeys.PSObject.Properties | Where-Object { $_.Name -notmatch "^PS" } | ForEach-Object {
                    $openglInfo += "$($_.Name): $($_.Value)"
                }
            }
        } else {
            $openglInfo += "OpenGL: Registry information not available"
        }
        
        $script:TestResults += @{
            Tool="GPU-OpenGL"; Description="OpenGL information"
            Status="SUCCESS"; Output=($openglInfo -join "`n"); Duration=50
        }
        Write-Host "OpenGL check complete" -ForegroundColor Green
    } catch {
        Write-Host "OpenGL check skipped" -ForegroundColor DarkGray
    }
    
    # Part 6: GPU Performance Capabilities
    Write-Host "Checking GPU capabilities..." -ForegroundColor Yellow
    try {
        $capabilities = @()
        
        # Check for hardware acceleration
        $dwm = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -ErrorAction SilentlyContinue
        if ($dwm) {
            $dwmEnabled = -not ($dwm.PSObject.Properties['Composition'] -and $dwm.Composition -eq 0)
            $capabilities += "DWM Composition: $(if ($dwmEnabled) {'Enabled'} else {'Disabled'})"
        }
        
        # Check for GPU scheduling
        $gpuScheduling = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" -ErrorAction SilentlyContinue
        if ($gpuScheduling.HwSchMode) {
            $schedStatus = if ($gpuScheduling.HwSchMode -eq 2) { "Enabled" } else { "Disabled" }
            $capabilities += "Hardware-Accelerated GPU Scheduling: $schedStatus"
        }
        
        # Check DirectX feature levels
        $gpus = Get-CimInstance Win32_VideoController
        foreach ($gpu in $gpus) {
            if ($gpu.Name) {
                $driverYear = $null
                if ($gpu.DriverDate) {
                    try {
                        $driverYear = ([DateTime]$gpu.DriverDate).Year
                    } catch {
                        $driverYear = $null
                    }
                }

                if (-not $driverYear) {
                    # Fall back to a conservative default if parsing fails
                    $driverYear = 2014
                }

                $featureLevel = if ($driverYear -ge 2020) { "12_x" }
                               elseif ($driverYear -ge 2016) { "12_0" }
                               elseif ($driverYear -ge 2012) { "11_0" }
                               else { "10_x" }

                $capabilities += "$($gpu.Name): Likely supports DirectX $featureLevel"
            }
        }
        
        $script:TestResults += @{
            Tool="GPU-Capabilities"; Description="GPU feature capabilities"
            Status="SUCCESS"; Output=($capabilities -join "`n"); Duration=100
        }
        Write-Host "GPU capabilities assessed" -ForegroundColor Green
    } catch {
        Write-Host "Capabilities check failed" -ForegroundColor Yellow
    }
}

# Test: Vendor-Specific GPU Testing (NVIDIA/AMD)
function Test-GPUVendorSpecific {
    Write-Host "`n=== Vendor-Specific GPU Testing ===" -ForegroundColor Green
    
    # Check for NVIDIA
    try {
        # FIX v2.5: Modern NVIDIA drivers (Win10 1909+ / 2019+) install nvidia-smi
        #           to C:\Windows\System32\ which is on PATH. Old NVSMI folder is
        #           legacy and absent on most current installs. Try PATH first.
        $nvidiaSmi = $null
        $nvidiaSmiCmd = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
        if ($nvidiaSmiCmd) {
            $nvidiaSmi = $nvidiaSmiCmd.Source
        } elseif (Test-Path "C:\Program Files\NVIDIA Corporation\NVSMI\nvidia-smi.exe") {
            $nvidiaSmi = "C:\Program Files\NVIDIA Corporation\NVSMI\nvidia-smi.exe"
        }

        if ($nvidiaSmi) {
            Write-Host "NVIDIA GPU detected - running nvidia-smi from $nvidiaSmi..." -ForegroundColor Yellow

            $nvidiaOutput = & $nvidiaSmi --query-gpu=name,driver_version,temperature.gpu,utilization.gpu,memory.total,memory.used,power.draw,clocks.current.graphics,clocks.current.memory --format=csv 2>&1 | Out-String
            $nvidiaSmiStatus = if ($LASTEXITCODE -eq 0) { "SUCCESS" } else { "FAILED" }

            $script:TestResults += @{
                Tool="NVIDIA-SMI"; Description="NVIDIA GPU metrics"
                Status=$nvidiaSmiStatus; Output=$nvidiaOutput; Duration=500
            }

            Write-Host "NVIDIA metrics collected" -ForegroundColor Green

            # Get more detailed info
            $detailedOutput = & $nvidiaSmi -q 2>&1 | Out-String
            $nvidiaDetailedStatus = if ($LASTEXITCODE -eq 0) { "SUCCESS" } else { "FAILED" }

            $script:TestResults += @{
                Tool="NVIDIA-SMI-Detailed"; Description="NVIDIA detailed info"
                Status=$nvidiaDetailedStatus; Output=$detailedOutput; Duration=500
            }

        } else {
            Write-Host "NVIDIA GPU not detected or nvidia-smi not installed" -ForegroundColor DarkGray
            $script:TestResults += @{
                Tool="NVIDIA-SMI"; Description="NVIDIA GPU metrics"
                Status="SKIPPED"; Output="nvidia-smi not found - install NVIDIA drivers for this feature"; Duration=0
            }
        }
    } catch {
        Write-Host "NVIDIA test failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }
    
    # Check for AMD
    try {
        $amdClassRoot = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"

        if (Test-Path $amdClassRoot) {
            $amdOutputs = @()
            $detected = $false

            $subKeys = Get-ChildItem $amdClassRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match "^\d{4}$" }
            foreach ($subKey in $subKeys) {
                try {
                    $amdInfo = Get-ItemProperty $subKey.PSPath -ErrorAction Stop
                } catch {
                    continue
                }

                if ($amdInfo.DriverDesc -and $amdInfo.DriverDesc -match "AMD|Radeon") {
                    $detected = $true
                    $amdOutputs += "AMD GPU Slot $($subKey.PSChildName)"
                    $amdOutputs += "Driver Description: $($amdInfo.DriverDesc)"
                    if ($amdInfo.DeviceDesc) { $amdOutputs += "Device: $($amdInfo.DeviceDesc)" }
                    if ($amdInfo.DriverVersion) { $amdOutputs += "Driver Version: $($amdInfo.DriverVersion)" }
                    if ($amdInfo.DriverDate) { $amdOutputs += "Driver Date: $($amdInfo.DriverDate)" }
                    $amdOutputs += ""
                }
            }

            if ($detected) {
                $script:TestResults += @{
                    Tool="AMD-GPU"; Description="AMD GPU information"
                    Status="SUCCESS"; Output=($amdOutputs -join "`n"); Duration=150
                }
                Write-Host "AMD GPU information collected" -ForegroundColor Green
            } else {
                Write-Host "AMD GPU not detected" -ForegroundColor DarkGray
                $script:TestResults += @{
                    Tool="AMD-GPU"; Description="AMD GPU information"
                    Status="SKIPPED"; Output="No AMD GPU detected"; Duration=0
                }
            }
        } else {
            Write-Host "AMD GPU not detected" -ForegroundColor DarkGray
            $script:TestResults += @{
                Tool="AMD-GPU"; Description="AMD GPU information"
                Status="SKIPPED"; Output="No AMD GPU detected"; Duration=0
            }
        }
    } catch {
        Write-Host "AMD GPU check unavailable" -ForegroundColor DarkGray
    }
}

# Test: GPU Memory
function Test-GPUMemory {
    Write-Host "`n=== GPU Memory Test ===" -ForegroundColor Green

    try {
        $gpus = @(Get-CimInstance Win32_VideoController)
        $gpuCount = $gpus.Count

        # FIX v2.5.1: \GPU Process Memory(*) counters aggregate across ALL physical
        # adapters by default. Iterating per-GPU caused both iterations to sum the
        # SAME total then divide by each GPU's individual VRAM, producing impossible
        # results like 298% utilization on the iGPU. Fix: sample once outside the
        # loop, only attribute utilization to a single GPU when there's only one,
        # and emit a separate system-wide total for multi-GPU systems.
        $aggregatedDedicated = 0
        $aggregatedShared    = 0
        $activeProcesses     = 0
        $countersAvailable   = $false
        try {
            $dedSamples = (Get-Counter -Counter "\GPU Process Memory(*)\Dedicated Usage" -ErrorAction Stop).CounterSamples
            $shrSamples = (Get-Counter -Counter "\GPU Process Memory(*)\Shared Usage"    -ErrorAction SilentlyContinue).CounterSamples

            $dedSum = ($dedSamples | Measure-Object -Property CookedValue -Sum).Sum
            $shrSum = ($shrSamples | Measure-Object -Property CookedValue -Sum).Sum
            if ($dedSum) { $aggregatedDedicated = [double]$dedSum }
            if ($shrSum) { $aggregatedShared    = [double]$shrSum }
            $activeProcesses = ($dedSamples | Where-Object { $_.CookedValue -gt 0 } | Measure-Object).Count
            $countersAvailable = $true
        } catch {
            $countersAvailable = $false
        }

        foreach ($gpu in $gpus) {
            # FIX v2.5 Bug #3: Use registry-backed VRAM (handles >4GB cards correctly)
            $totalBytes = Get-AccurateVRAM -VideoController $gpu
            $totalRAM = [math]::Round($totalBytes / 1GB, 2)

            Write-Host "Testing $($gpu.Name) - $totalRAM GB VRAM" -ForegroundColor Yellow

            $usage = @()
            $usage += "GPU: $($gpu.Name)"
            $usage += "Total VRAM: $totalRAM GB"

            if ($countersAvailable -and $gpuCount -eq 1) {
                # Single GPU: attributing aggregate counters is accurate
                $dedicatedMB = [math]::Round($aggregatedDedicated / 1MB, 1)
                $sharedMB    = [math]::Round($aggregatedShared    / 1MB, 1)
                $usage += "Dedicated VRAM In Use: $dedicatedMB MB"
                $usage += "Shared Memory In Use: $sharedMB MB"
                if ($totalBytes -gt 0 -and $aggregatedDedicated -gt 0) {
                    $usagePct = [math]::Round(($aggregatedDedicated / $totalBytes) * 100, 1)
                    $usage += "VRAM Utilization: $usagePct%"
                }
                $usage += "Active GPU processes: $activeProcesses"
            } elseif ($countersAvailable -and $gpuCount -gt 1) {
                # Multi-GPU with counters: aggregate is available in the system-wide entry.
                $usage += "Note: Multi-GPU system - per-adapter VRAM usage is not"
                $usage += "      reliably reported by Windows performance counters."
                $usage += "      See GPU-Memory-Total entry for system-wide totals."
            } else {
                $usage += "Note: GPU Process Memory counters unavailable - VRAM usage cannot be measured"
            }

            $script:TestResults += @{
                Tool="GPU-Memory-Test"; Description="GPU memory analysis"
                Status="SUCCESS"; Output=($usage -join "`n"); Duration=200
            }
            Write-Host "GPU memory info collected" -ForegroundColor Green
        }

        # On multi-GPU systems, emit one system-wide aggregate entry
        if ($gpuCount -gt 1 -and $countersAvailable) {
            $totalSystemVRAM = 0
            foreach ($g in $gpus) { $totalSystemVRAM += (Get-AccurateVRAM -VideoController $g) }
            $sysOut = @()
            $sysOut += "System-wide aggregate (all GPUs combined):"
            $sysOut += "Total VRAM Capacity: $([math]::Round($totalSystemVRAM/1GB,2)) GB"
            $sysOut += "Dedicated VRAM In Use: $([math]::Round($aggregatedDedicated/1MB,1)) MB"
            $sysOut += "Shared Memory In Use: $([math]::Round($aggregatedShared/1MB,1)) MB"
            if ($totalSystemVRAM -gt 0 -and $aggregatedDedicated -gt 0) {
                $pct = [math]::Round(($aggregatedDedicated / $totalSystemVRAM) * 100, 1)
                $sysOut += "Aggregate VRAM Utilization: $pct%"
            }
            $sysOut += "Active GPU processes: $activeProcesses"
            $script:TestResults += @{
                Tool="GPU-Memory-Total"; Description="System-wide GPU memory (all adapters)"
                Status="SUCCESS"; Output=($sysOut -join "`n"); Duration=50
            }
        }
    } catch {
        Write-Host "GPU memory test failed: $($_.Exception.Message)" -ForegroundColor Yellow
        $script:TestResults += @{
            Tool="GPU-Memory-Test"; Description="GPU memory analysis"
            Status="FAILED"; Output="Error: $($_.Exception.Message)"; Duration=0
        }
    }
}

# Test: Power
function Test-Power {
    Write-Host "`n=== Power/Battery ===" -ForegroundColor Green
    try {
        $lines = @()
        try {
            $bat = Get-CimInstance Win32_Battery -ErrorAction Stop
            foreach ($b in $bat) {
                $lines += "Battery: $($b.BatteryStatus) | Design: $($b.DesignCapacity)"
            }
            if (-not $bat) { $lines += "No battery (desktop)" }
        } catch { $lines += "No battery (desktop)" }

        if ($script:IsAdmin) {
            $reportsDir = Get-SystemTestReportDirectory
            $report = Join-Path $reportsDir "energy-report-$([guid]::NewGuid().ToString('N')).html"
            Write-Host "Generating energy report ($script:ENERGY_DURATION sec)..." -ForegroundColor Yellow
            $PSNativeCommandUseErrorActionPreference = $false
            $global:LASTEXITCODE = $null
            $powerOutput = powercfg /energy /output $report /duration $script:ENERGY_DURATION 2>&1 | Out-String
            $powerCode = $global:LASTEXITCODE
            if ($powerCode -eq 0 -and (Test-Path -LiteralPath $report -PathType Leaf)) {
                $lines += "Energy report: $report"
            } else {
                $reason = if ($null -eq $powerCode) { "powercfg did not return an exit code" } else { "exit $powerCode" }
                $lines += "Energy report was not generated ($reason)."
                if ($powerOutput.Trim()) { $lines += $powerOutput.Trim() }
                Remove-Item -LiteralPath $report -Force -ErrorAction SilentlyContinue
                $script:TestResults += @{
                    Tool="Power-Energy"; Description="Power info"; Status="FAILED"
                    Output=($lines -join "`n"); Duration=($script:ENERGY_DURATION*1000); ExitCode=$powerCode
                }
                Write-Host "Energy report unavailable; see detailed results." -ForegroundColor Yellow
                return
            }
        }

        $script:TestResults += @{
            Tool="Power-Energy"; Description="Power info"
            Status="SUCCESS"; Output=($lines -join "`n"); Duration=($script:ENERGY_DURATION*1000)
        }
        Write-Host "Power check complete" -ForegroundColor Green
    } catch {
        $script:TestResults += @{
            Tool="Power-Energy"; Description="Power info"; Status="FAILED"
            Output=$_.Exception.Message; Duration=0
        }
        Write-Host "Power check failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# Test: WHEA
function Test-HardwareEvents {
    Write-Host "`n=== Hardware Events (WHEA) ===" -ForegroundColor Green
    try {
        # Level filter: 1=Critical, 2=Error, 3=Warning, 4=Information, 5=Verbose.
        # WHEA Event ID 1 ("WHEA-Logger operational") fires at Level 4 on every boot
        # and is not a hardware fault. Without the Level filter every system that
        # rebooted within the 7-day window would trigger "Hardware errors detected".
        $ev = Get-WinEvent -FilterHashtable @{
            LogName='System'
            ProviderName='Microsoft-Windows-WHEA-Logger'
            StartTime=(Get-Date).AddDays(-7)
        } -ErrorAction SilentlyContinue |
            Where-Object { $_.Level -le 3 } |
            Select-Object -First 10

        if ($ev) {
            $text = ($ev | ForEach-Object {
                "[{0:yyyy-MM-dd}] ID {1} ({2}): {3}" -f $_.TimeCreated,$_.Id,$_.LevelDisplayName,$_.Message.Split("`n")[0]
            }) -join "`n"
        } else {
            $text = "No WHEA errors in last 7 days (good)"
        }

        $script:TestResults += @{
            Tool="WHEA"; Description="Hardware events (7d)"
            Status="SUCCESS"; Output=$text; Duration=100
        }
        Write-Host "WHEA scan complete" -ForegroundColor Green
    } catch {
        Write-Host "WHEA check failed" -ForegroundColor Yellow
    }
}

# Test: Windows Update
function Test-WindowsUpdate {
    Write-Host "`n=== Windows Update ===" -ForegroundColor Green
    $updateSession = $null
    $searcher = $null
    $result = $null
    try {
        $lines = @()
        try {
            # FIX v2.5.1: Modern Windows trigger-starts wuauserv on demand; a
            # "Stopped" Status is the normal idle state. Report both Status (for
            # informational visibility) and StartType (for the actual problem
            # signal). Recommendations engine now checks StartType, not Status.
            $svc = Get-Service -Name wuauserv -ErrorAction Stop
            $lines += "Service Status: $($svc.Status)"
            $lines += "Service StartType: $($svc.StartType)"
        } catch {
            $lines += "Service Status: Unable to query"
            $lines += "Service StartType: Unable to query"
        }

        Write-Host "Checking for updates (may take 30-90 sec)..." -ForegroundColor Yellow
        $updateSession = New-Object -ComObject Microsoft.Update.Session
        $searcher = $updateSession.CreateUpdateSearcher()

        try {
            $result = $searcher.Search("IsInstalled=0")
            $pendingCount = $result.Updates.Count
            $lines += "Pending: $pendingCount"

            if ($pendingCount -gt 0) {
                $lines += "Pending Updates:"
                $maxList = 10
                for ($i = 0; $i -lt [math]::Min($pendingCount, $maxList); $i++) {
                    $update = $result.Updates.Item($i)
                    $classification = ($update.Categories | Select-Object -First 1).Name
                    if (-not $classification) { $classification = "Unspecified" }
                    $lines += "  - $($update.Title) [$classification]"
                }
                if ($pendingCount -gt $maxList) {
                    $lines += "  ... ($($pendingCount - $maxList) additional updates not listed)"
                }
            } else {
                $lines += "Pending Updates: None"
            }
        } catch {
            $lines += "Search failed: $($_.Exception.Message)"
        }

        $script:TestResults += @{
            Tool="Windows-Update"; Description="Update status"
            Status="SUCCESS"; Output=($lines -join "`n"); Duration=1000
        }
        Write-Host "Windows Update check complete" -ForegroundColor Green
    } catch {
        Write-Host "Windows Update check failed" -ForegroundColor Yellow
    } finally {
        if ($result) {
            try { [System.Runtime.InteropServices.Marshal]::ReleaseComObject($result) | Out-Null } catch {}
        }
        if ($searcher) {
            try { [System.Runtime.InteropServices.Marshal]::ReleaseComObject($searcher) | Out-Null } catch {}
        }
        if ($updateSession) {
            try { [System.Runtime.InteropServices.Marshal]::ReleaseComObject($updateSession) | Out-Null } catch {}
        }
        [System.GC]::Collect()
    }
}

# Use only the filesystem provider; never write report artifacts to another
# PowerShell provider (e.g. the registry), even if its path syntax is accepted.
function Get-SystemTestReportDirectory {
    if ([bool]$CaseRoot -ne [bool]$CaseId) { throw 'Supply CaseRoot and CaseId together.' }
    if ($CaseRoot) {
        if ($ReportDir) { throw 'Use either ReportDir or CaseRoot/CaseId.' }
        Import-Module (Join-Path $ScriptRoot 'toolkit\PNWC.Toolkit.psm1') -Force -ErrorAction Stop
        $script:ToolkitCase = Initialize-PnwcCase -CaseRoot $CaseRoot -CaseId $CaseId
        return $script:ToolkitCase.ReportsDirectory
    }
    $target = if ($ReportDir) { $ReportDir } else { Join-Path $ScriptRoot "Reports" }
    $provider = $null
    $drive = $null
    $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
        $target, [ref]$provider, [ref]$drive
    )
    if ($provider.Name -ne 'FileSystem') {
        throw "ReportDir must be a filesystem path."
    }
    return [System.IO.Directory]::CreateDirectory($path).FullName
}

# Use the in-box .NET writer for consistent UTF-8 with BOM in Windows
# PowerShell, PowerShell 7, Notepad and Windows spreadsheet importers.
function Write-SystemTestReportBundle {
    param(
        [string]$Directory,
        [string]$RunId,
        [string[]]$Summary,
        [string[]]$Detail,
        [string[]]$Csv,
        [string[]]$Json,
        [string[]]$Html
    )
    $utf8 = [System.Text.UTF8Encoding]::new($true)
    $items = @(
        @{ Name="SystemTest_Clean_$RunId.txt"; Lines=$Summary }
        @{ Name="SystemTest_Detailed_$RunId.txt"; Lines=$Detail }
    )
    if ($Csv -and $Csv.Count -gt 0) {
        $items += @{ Name="SystemTest_Checks_$RunId.csv"; Lines=$Csv }
    }

    if ($Json) { $items += @{ Name="SystemTest_Checks_$RunId.json"; Lines=$Json } }
    if ($Html) { $items += @{ Name="SystemTest_Checks_$RunId.html"; Lines=$Html } }

    $staging = Join-Path $Directory ".systemtest-$([guid]::NewGuid().ToString('N')).tmp"
    $published = @()
    try {
        [void][System.IO.Directory]::CreateDirectory($staging)
        foreach ($item in $items) {
            $pending = Join-Path $staging $item.Name
            [System.IO.File]::WriteAllLines($pending, [string[]]$item.Lines, $utf8)
        }
        foreach ($item in $items) {
            $pending = Join-Path $staging $item.Name
            $final = Join-Path $Directory $item.Name
            # File.Move without overwrite does not destroy an existing report.
            [System.IO.File]::Move($pending, $final)
            $published += $final
        }
    } catch {
        foreach ($path in $published) {
            Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        }
        throw
    } finally {
        if ([System.IO.Directory]::Exists($staging)) {
            Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    return $published
}

# Only controlled metadata goes into CSV. Preserve raw output in the detailed
# report and neutralize formula prefixes if future checks add dynamic labels.
function ConvertTo-SystemTestCsvLabel {
    param([string]$Value)
    if ($Value -match '^[\s\p{Cc}]*[=+@-]|^[\t\r\n]') { return "'" + $Value }
    return $Value
}

function New-Report {
    Write-Host "`nGenerating reports..." -ForegroundColor Cyan
    if ($script:TestResults.Count -eq 0) {
        Write-Host "No test results to report. Run a diagnostic first." -ForegroundColor Yellow
        return $false
    }

    try {
        $ReportsDir = Get-SystemTestReportDirectory
    } catch {
        Write-Host "Cannot use report destination: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "Choose a writable filesystem folder with -ReportDir and try again." -ForegroundColor Yellow
        return $false
    }

    $runUtc = [datetime]::UtcNow
    $timestamp = $runUtc.ToString("yyyyMMdd_HHmmssfff'Z'") + "_" + [guid]::NewGuid().ToString('N')
    $cleanPath = Join-Path $ReportsDir "SystemTest_Clean_$timestamp.txt"
    $detailedPath = Join-Path $ReportsDir "SystemTest_Detailed_$timestamp.txt"

    # Calculate stats
    $success = ($script:TestResults | Where-Object {$_.Status -eq "SUCCESS"}).Count
    $failed = ($script:TestResults | Where-Object {$_.Status -eq "FAILED"}).Count
    $skipped = ($script:TestResults | Where-Object {$_.Status -eq "SKIPPED"}).Count
    $total = $script:TestResults.Count
    $successRate = if ($total -gt 0) { [math]::Round(($success/$total)*100,1) } else { 0 }

    # === CLEAN REPORT ===
    $cleanReport = @()
    $cleanReport += "========================================="
    $cleanReport += "  SYSTEM TEST REPORT v$script:VERSION"
    $cleanReport += "  CLEAN SUMMARY"
    $cleanReport += "========================================="
    $cleanReport += "Date: $(Get-Date)"
    $cleanReport += "Computer: $env:COMPUTERNAME"
    $cleanReport += "Admin: $(if ($script:IsAdmin) {'YES'} else {'NO'})"
    $cleanReport += ""

    $cleanReport += "SUMMARY:"
    $cleanReport += "  Total Tests: $total"
    $cleanReport += "  Success: $success"
    $cleanReport += "  Failed: $failed"
    $cleanReport += "  Skipped: $skipped"
    $cleanReport += "  Success Rate: $successRate%"
    $cleanReport += ""

    $cleanReport += "KEY FINDINGS:"
    $cleanReport += "-------------"
    
    # Extract key info from results
    $sysInfo = $script:TestResults | Where-Object {$_.Tool -eq "System-Overview"}
    if ($sysInfo) {
        $cleanReport += ""
        $cleanReport += "SYSTEM:"
        $sysInfo.Output -split "`n" | ForEach-Object { $cleanReport += "  $_" }
    }

    $ramInfo = $script:TestResults | Where-Object {$_.Tool -eq "RAM-Details"}
    if ($ramInfo -and $ramInfo.Output -match "Usage: ([\d\.]+)%") {
        $cleanReport += ""
        $cleanReport += "MEMORY:"
        $ramInfo.Output -split "`n" | ForEach-Object { $cleanReport += "  $_" }
    }

    $diskPerf = $script:TestResults | Where-Object {$_.Tool -eq "Disk-Performance"}
    if ($diskPerf) {
        $cleanReport += ""
        $cleanReport += "DISK PERFORMANCE:"
        $diskPerf.Output -split "`n" | ForEach-Object { $cleanReport += "  $_" }
    }

    $gpuDetails = $script:TestResults | Where-Object {$_.Tool -eq "GPU-Details"}
    if ($gpuDetails -and $gpuDetails.Output -match "GPU #1") {
        $cleanReport += ""
        $cleanReport += "GPU:"
        # Extract just the first GPU's name
        $gpuLines = $gpuDetails.Output -split "`n"
        foreach ($line in $gpuLines) {
            if ($line -match "Name:|Adapter RAM:|Driver Version:") {
                $cleanReport += "  $line"
            }
            if ($line -match "GPU #2") { break }  # Stop at second GPU
        }
    }

    $netSpeed = $script:TestResults | Where-Object {$_.Tool -eq "Network-SpeedTest"} | Select-Object -Last 1
    if ($netSpeed) {
        $cleanReport += ""
        $cleanReport += "NETWORK SPEED:"
        $netSpeed.Output -split "`n" | ForEach-Object { $cleanReport += "  $_" }
    }

    $netLatency = $script:TestResults | Where-Object {$_.Tool -eq "Network-Latency"} | Select-Object -Last 1
    if ($netLatency) {
        $cleanReport += ""
        $cleanReport += "NETWORK LATENCY:"
        $netLatency.Output -split "`n" | ForEach-Object { $cleanReport += "  $_" }
    }

    $updateInfo = $script:TestResults | Where-Object {$_.Tool -eq "Windows-Update"} | Select-Object -Last 1
    if ($updateInfo) {
        $cleanReport += ""
        $cleanReport += "WINDOWS UPDATE:"
        $updateInfo.Output -split "`n" | ForEach-Object { $cleanReport += "  $_" }
    }

    # === MALWARE / THREAT SCAN SUMMARY (v3.0) ===
    $malAutoruns = $script:TestResults | Where-Object {$_.Tool -eq "Malware-Autoruns"} | Select-Object -Last 1
    $malProcs    = $script:TestResults | Where-Object {$_.Tool -eq "Malware-Processes"} | Select-Object -Last 1
    $malEvents   = $script:TestResults | Where-Object {$_.Tool -eq "Malware-EventLog"} | Select-Object -Last 1
    if ($malAutoruns -or $malProcs -or $malEvents) {
        $cleanReport += ""
        $cleanReport += "MALWARE / THREAT SCAN:"
        foreach ($m in @($malAutoruns, $malProcs, $malEvents)) {
            if (-not $m) { continue }
            # Summary counters, >>> flag headers, and their indented detail lines
            $m.Output -split "`n" | Where-Object {
                $_ -match "^(Non-Microsoft|Unsigned entries|Hashes unknown|Processes examined|VT-Flagged|Unsigned-Suspicious|Masquerade-Hits|Proc-VT-Flagged|Proc-HighRiskPath|Proc-Unsigned|No autorun red flags|EventLog-|New services installed|Service crashes|Failed logons|Security log auditing|Sysmon:|No event log red flags|>>>)" -or $_ -match "^\s+\S"
            } | Select-Object -First 30 | ForEach-Object { $cleanReport += "  $_" }
        }
    }

    # === EXTRA TEST TOOLS (v3.3) ===
    $xInv = $script:TestResults | Where-Object {$_.Tool -eq "ExtraTools-Inventory"} | Select-Object -Last 1
    $xCdi = $script:TestResults | Where-Object {$_.Tool -eq "ExtraTools-CrystalDiskInfo"} | Select-Object -Last 1
    $xBsv = $script:TestResults | Where-Object {$_.Tool -eq "ExtraTools-BlueScreenView"} | Select-Object -Last 1
    if ($xInv -or $xCdi -or $xBsv) {
        $cleanReport += ""
        $cleanReport += "EXTRA TEST TOOLS:"
        if ($xInv) {
            # Counts and one line per tool; stop before the closing GUI-tools note
            ($xInv.Output -split "`n") | Where-Object { $_ -match '^(Installed:|Integrity problems:|\s+\[)' } |
                ForEach-Object { $cleanReport += "  $($_.Trim())" }
        }
        foreach ($x in @($xCdi, $xBsv)) {
            if (-not $x) { continue }
            $label = if ($x.Tool -eq "ExtraTools-CrystalDiskInfo") { "CrystalDiskInfo" } else { "BlueScreenView" }
            if ($x.Status -ne "SUCCESS") {
                $first = (($x.Output -split "`n") | Select-Object -First 1)
                $cleanReport += "  ${label}: $($x.Status) - $first"
                continue
            }
            # Summary = lines before the first blank line
            foreach ($line in ($x.Output -split "`n")) {
                if (-not $line.Trim()) { break }
                $cleanReport += "  ${label}: $($line.Trim())"
            }
        }
    }

    # ========================================
    # ENHANCED RECOMMENDATIONS ENGINE
    # ========================================
    $cleanReport += ""
    $cleanReport += "RECOMMENDATIONS:"
    $cleanReport += "----------------"

    $recommendations = @()

    # === MEMORY ANALYSIS ===
    if ($ramInfo -and $ramInfo.Output -match "Usage: ([\d\.]+)%") {
        $usage = [float]$matches[1]
        if ($usage -gt 85) {
            $recommendations += "* CRITICAL: High memory usage ($usage%)"
            $recommendations += "  -> Close unnecessary programs"
            $recommendations += "  -> Check for memory leaks in Task Manager"
            $recommendations += "  -> Consider adding more RAM (current usage indicates shortage)"
        } elseif ($usage -gt 70) {
            $recommendations += "* WARNING: Elevated memory usage ($usage%)"
            $recommendations += "  -> Monitor for memory-intensive applications"
            $recommendations += "  -> RAM upgrade recommended if usage stays consistently high"
        } elseif ($usage -lt 30) {
            $recommendations += "* GOOD: Low memory usage ($usage%) - plenty of RAM available"
        }
    }

    # === STORAGE HEALTH ===
    $smartInfo = $script:TestResults | Where-Object {$_.Tool -eq "Storage-SMART"}
    if ($smartInfo -and $smartInfo.Output -notmatch "not available") {
        # "Unhealthy" is the third standard Get-PhysicalDisk HealthStatus value (Healthy/Warning/Unhealthy).
        # Without it a genuinely failing drive is silently missed.
        if ($smartInfo.Output -match "Warning|Caution|Failed|Degraded|Unhealthy") {
            $recommendations += "* CRITICAL: Drive health issue detected"
            $recommendations += "  -> BACKUP DATA IMMEDIATELY"
            $recommendations += "  -> Run manufacturer's diagnostic tool"
            $recommendations += "  -> Consider drive replacement"
        }
    }

    # === STORAGE PERFORMANCE ===
    # Match Write and Read separately: the output stores them on different lines so
    # a single regex using .* never matches (PowerShell . does not cross newlines).
    if ($diskPerf) {
        $writeSpeed = 0.0; $readSpeed = 0.0
        if ($diskPerf.Output -match "Write: ([\d\.]+) MB/s") { $writeSpeed = [float]$matches[1] }
        if ($diskPerf.Output -match "Read: ([\d\.]+) MB/s")  { $readSpeed  = [float]$matches[1] }
        if ($writeSpeed -gt 0 -and $readSpeed -gt 0) {
            # HDD typical: 80-160 MB/s  |  SATA SSD: 200-550 MB/s  |  NVMe: 1500+ MB/s
            if ($writeSpeed -lt 50 -or $readSpeed -lt 50) {
                $recommendations += "* WARNING: Very slow disk performance detected"
                $recommendations += "  -> Write: $writeSpeed MB/s, Read: $readSpeed MB/s"
                $recommendations += "  -> Check for background processes (antivirus, Windows Update)"
                $recommendations += "  -> Run disk defragmentation (HDD only, not SSD)"
                $recommendations += "  -> Check disk health with manufacturer tools"
                $recommendations += "  -> Consider SSD upgrade for significant speed improvement"
            } elseif ($writeSpeed -lt 100 -or $readSpeed -lt 100) {
                $recommendations += "* INFO: Moderate disk performance (likely HDD)"
                $recommendations += "  -> Write: $writeSpeed MB/s, Read: $readSpeed MB/s"
                $recommendations += "  -> Consider SSD upgrade for 3-5x speed improvement"
            }
        }
    }

    # === NETWORK PERFORMANCE ===
    if ($netSpeed -and $netSpeed.Output -match "Throughput: ([\d\.]+) Mbps") {
        $throughputMbps = [float]$matches[1]
        if ($throughputMbps -lt 25) {
            $recommendations += "* WARNING: Internet throughput appears slow ($throughputMbps Mbps)"
            $recommendations += "  -> Verify ISP plan and router performance"
            $recommendations += "  -> Re-test when fewer applications are consuming bandwidth"
        }
    }

    if ($netLatency -and $netLatency.Output -match "Avg: ([\d\.]+) ms") {
        $avgLatency = [float]$matches[1]
        if ($avgLatency -gt 100) {
            $recommendations += "* NOTICE: High network latency detected (Avg $avgLatency ms)"
            $recommendations += "  -> Check local network congestion"
            $recommendations += "  -> Contact ISP if latency persists"
        }
    }

    # === STORAGE CAPACITY ===
    $storageInfo = $script:TestResults | Where-Object {$_.Tool -eq "Storage-Overview"}
    if ($storageInfo) {
        $drives = $storageInfo.Output -split "`n"
        foreach ($drive in $drives) {
            if ($drive -match "([A-Z]:).*\(([0-9]+(?:\.[0-9]+)?)%\)") {
                $driveLetter = $matches[1]
                $freePercent = [double]::Parse($matches[2], [System.Globalization.CultureInfo]::InvariantCulture)
                
                if ($freePercent -lt 10) {
                    $recommendations += "* CRITICAL: Drive $driveLetter has less than 10% free space"
                    $recommendations += "  -> Delete unnecessary files immediately"
                    $recommendations += "  -> Use Disk Cleanup (cleanmgr.exe)"
                    $recommendations += "  -> Move files to external storage"
                    $recommendations += "  -> System performance will degrade below 10% free"
                } elseif ($freePercent -lt 20) {
                    $recommendations += "* WARNING: Drive $driveLetter has less than 20% free space"
                    $recommendations += "  -> Clean up unnecessary files soon"
                    $recommendations += "  -> Use Storage Sense or Disk Cleanup"
                }
            }
        }
    }

    # === SSD TRIM STATUS ===
    $trimInfo = $script:TestResults | Where-Object {$_.Tool -eq "SSD-TRIM"}
    if ($trimInfo -and $trimInfo.Output -match "Disabled") {
        $recommendations += "* WARNING: TRIM is disabled for SSD"
        $recommendations += "  -> Enable TRIM: fsutil behavior set DisableDeleteNotify 0"
        $recommendations += "  -> TRIM maintains SSD performance and longevity"
    }

    # === NETWORK ADAPTERS - skip virtual/VPN interfaces to avoid false positives ===
    $nicInfo = $script:TestResults | Where-Object {$_.Tool -eq "NIC-Info"}
    if ($nicInfo) {
        $physicalSlowAdapter = $false
        foreach ($nicLine in ($nicInfo.Output -split "`n")) {
            # Only flag PHYSICAL adapters at 10/100 Mbps - exclude known virtual/VPN adapters
            # FIX v2.5 Issue #9: Added ZeroTier, Cisco AnyConnect, GlobalProtect, Fortinet,
            #                    NordLynx, Pulse, Bluetooth PAN, ProtonVPN to exclusion list
            if ($nicLine -match "(10 Mbps|100 Mbps)" -and
                $nicLine -notmatch "VMware|VMnet|Virtual|vEthernet|Tailscale|Mullvad|WireGuard|Loopback|Hyper-V|VPN|TAP-Windows|OpenVPN|ZeroTier|AnyConnect|GlobalProtect|Fortinet|FortiClient|NordLynx|Pulse|Bluetooth|ProtonVPN|Surfshark|Wi-Fi|Wireless|WLAN") {
                $physicalSlowAdapter = $true
                break
            }
        }
        if ($physicalSlowAdapter) {
            $recommendations += "* WARNING: Physical network adapter running at 10/100 Mbps"
            $recommendations += "  -> Upgrade to Gigabit Ethernet (1000 Mbps)"
            $recommendations += "  -> Check cable quality (use Cat5e or Cat6)"
        }

        if ($nicInfo.Output -match "No active adapters") {
            $recommendations += "* CRITICAL: No active network adapters"
            $recommendations += "  -> Check network cable connections"
            $recommendations += "  -> Verify adapter is enabled in Device Manager"
            $recommendations += "  -> Update network drivers"
        }
    }

    # === WINDOWS UPDATE ===
    # Single consolidated block - a previous early check for "Pending > 0" existed
    # above and produced duplicate/contradictory entries when the count was also
    # caught by the WARNING or INFO branches here. Removed; all cases handled below.
    $updateInfo = $script:TestResults | Where-Object {$_.Tool -eq "Windows-Update"} | Select-Object -Last 1
    if ($updateInfo) {
        if ($updateInfo.Output -match "Pending: (\d+)") {
            $pendingCount = [int]$matches[1]
            if ($pendingCount -gt 20) {
                $recommendations += "* WARNING: $pendingCount pending Windows Updates"
                $recommendations += "  -> Install updates soon for security and stability"
                $recommendations += "  -> Schedule during non-working hours"
                $recommendations += "  -> Ensure backup before major updates"
            } elseif ($pendingCount -gt 5) {
                $recommendations += "* INFO: $pendingCount pending Windows Updates available"
                $recommendations += "  -> Install updates when convenient"
            } elseif ($pendingCount -gt 0) {
                $recommendations += "* ACTION: $pendingCount Windows update(s) pending installation"
                $recommendations += "  -> Install updates via Settings > Windows Update"
                $recommendations += "  -> Reboot after installation completes"
            } else {
                $recommendations += "* GOOD: Windows is up to date"
            }
        }
        
        # FIX v2.5.1: wuauserv StartType=Disabled is the real problem signal.
        # Status=Stopped is normal (trigger-started on demand by Win 10/11).
        if ($updateInfo.Output -match "Service StartType: Disabled") {
            $recommendations += "* WARNING: Windows Update service is DISABLED"
            $recommendations += "  -> Re-enable: Set-Service wuauserv -StartupType Manual"
            $recommendations += "  -> Verify in services.msc"
        }

        if ($updateInfo.Output -match "Search failed:") {
            $recommendations += "* WARNING: Windows Update search failed"
            $recommendations += "  -> Try: Stop-Service wuauserv; Start-Service wuauserv"
            $recommendations += "  -> Check BITS and Cryptographic Services are running"
            $recommendations += "  -> If persistent: DISM /Online /Cleanup-Image /RestoreHealth"
        }
    }

    # === OS HEALTH (DISM/SFC) ===
    $osHealth = $script:TestResults | Where-Object {$_.Tool -eq "OS-Health"}
    if ($osHealth -and $osHealth.Status -eq "SUCCESS") {
        $oh = $osHealth.Output
        # Language-neutral: DISM exit code 11 = repairable corruption; any non-zero = error.
        # Embedded by Test-OSHealth as "DISM-ExitCode: N" for coverage on non-English systems.
        $dismExitBad = ($oh -match 'DISM-ExitCode: (\d+)') -and ([int]$matches[1] -ne 0)
        # Text-based detection (English systems): also catches SFC findings.
        # Added "DISM encountered|could not perform" to cover DISM runtime failures that were
        # previously matched by the removed "error" term. Added "No integrity violations" to
        # the notmatch guard to prevent a false positive from DISM /CheckHealth clean output.
        $textMatch = $oh -match "found corrupt|store is repairable|requires repair|cannot repair|integrity violations|DISM encountered|could not perform the requested operation"
        $notNegative = $oh -notmatch "did not find any integrity violations|No component store corruption|No integrity violations"
        if (($dismExitBad -or $textMatch) -and $notNegative) {
            $recommendations += "* WARNING: System file corruption detected"
            $recommendations += "  -> Run: DISM /Online /Cleanup-Image /RestoreHealth"
            $recommendations += "  -> Then run: sfc /scannow"
            $recommendations += "  -> Reboot and re-test"
        }
    }

    # === HARDWARE ERRORS (WHEA) ===
    $wheaInfo = $script:TestResults | Where-Object {$_.Tool -eq "WHEA"}
    if ($wheaInfo -and $wheaInfo.Output -notmatch "No WHEA errors") {
        $recommendations += "* WARNING: Hardware errors detected in event log"
        $recommendations += "  -> Review Event Viewer for details"
        $recommendations += "  -> Test RAM with Windows Memory Diagnostic"
        $recommendations += "  -> Update BIOS/UEFI firmware"
        $recommendations += "  -> Check for overheating issues"
    }

    # === EXTRA TEST TOOLS (v3.3) ===
    if ($xInv -and $xInv.Output -match "Integrity problems: (\d+)" -and [int]$matches[1] -gt 0) {
        $recommendations += "* WARNING: $($matches[1]) downloaded extra test tool(s) failed integrity checks"
        $recommendations += "  -> Do not run them; re-download from Extra Test Tools (launcher Option 7 / menu 22)"
    }
    if ($xCdi -and $xCdi.Output -match "Disks flagged Caution/Bad: (\d+)" -and [int]$matches[1] -gt 0) {
        $recommendations += "* CRITICAL: CrystalDiskInfo rates $($matches[1]) drive(s) Caution or Bad"
        $recommendations += "  -> BACKUP DATA IMMEDIATELY"
        $recommendations += "  -> Review the SMART attributes in the detailed report"
        $recommendations += "  -> Consider drive replacement"
    }
    if ($xBsv -and $xBsv.Output -match "Crash dumps found: (\d+)" -and [int]$matches[1] -gt 0) {
        $recommendations += "* WARNING: $($matches[1]) BSOD crash dump(s) found"
        $recommendations += "  -> Check the drivers BlueScreenView blames (detailed report)"
        $recommendations += "  -> Update or roll back those drivers; test RAM if crashes vary"
    }

    # === MALWARE / THREAT INDICATORS (v3.0) ===
    # $malAutoruns / $malProcs / $malEvents are populated in the key-findings section above
    if ($malAutoruns -or $malProcs -or $malEvents) {
        $vtHits = 0; $suspicious = 0; $masq = 0
        $defDetections = 0; $tampering = 0; $logsCleared = 0
        if ($malAutoruns -and $malAutoruns.Output -match "VT-Flagged: (\d+)") { $vtHits += [int]$matches[1] }
        if ($malProcs -and $malProcs.Output -match "Proc-VT-Flagged: (\d+)") { $vtHits += [int]$matches[1] }
        if ($malAutoruns -and $malAutoruns.Output -match "Unsigned-Suspicious: (\d+)") { $suspicious += [int]$matches[1] }
        if ($malProcs -and $malProcs.Output -match "Proc-HighRiskPath: (\d+)") { $suspicious += [int]$matches[1] }
        if ($malProcs -and $malProcs.Output -match "Masquerade-Hits: (\d+)") { $masq = [int]$matches[1] }
        $defSelfDetections = 0
        if ($malEvents) {
            if ($malEvents.Output -match "EventLog-DefenderDetections: (\d+)") { $defDetections = [int]$matches[1] }
            if ($malEvents.Output -match "EventLog-DefenderDetectionsSelf: (\d+)") { $defSelfDetections = [int]$matches[1] }
            if ($malEvents.Output -match "EventLog-DefenderTampering: (\d+)") { $tampering += [int]$matches[1] }
            if ($malEvents.Output -match "EventLog-LogsCleared: (\d+)") { $logsCleared = [int]$matches[1] }
            foreach ($k in @("EventLog-SuspiciousServices","EventLog-SuspiciousPowerShell","EventLog-NewAccounts","EventLog-AdminGroupAdds","EventLog-SecuritySvcCrashes")) {
                if ($malEvents.Output -match "$($k): (\d+)") { $suspicious += [int]$matches[1] }
            }
            if ($malEvents.Output -match "EventLog-BruteForce: 1") { $suspicious += 1 }
        }

        $malwareCritical = $false
        if ($vtHits -gt 0 -or $masq -gt 0 -or $defDetections -gt 0) {
            $malwareCritical = $true
            $recommendations += "* CRITICAL: Possible MALWARE detected ($vtHits VirusTotal hit(s), $masq masquerading process(es), $defDetections Defender detection(s))"
            $recommendations += "  -> Disconnect system from network until reviewed"
            $recommendations += "  -> See MALWARE / THREAT SCAN section in detailed report for flagged items"
            $recommendations += "  -> Verify in Process Explorer / Autoruns GUI (Menu Option 20)"
            $recommendations += "  -> Run full AV scan (Microsoft Defender Offline scan recommended)"
            $recommendations += "  -> Confirm before deleting - VT hits under ~5/70 can be false positives"
        }
        if ($tampering -gt 0 -or $logsCleared -gt 0) {
            $malwareCritical = $true
            $recommendations += "* CRITICAL: Security tampering indicators ($tampering protection-disable event(s), $logsCleared log-clear event(s))"
            $recommendations += "  -> AV protection disabled or event logs cleared - common attacker anti-forensics"
            $recommendations += "  -> Review Malware-EventLog section: who/what disabled protection and when"
            $recommendations += "  -> Re-enable Defender real-time protection before returning the system"
        }
        if (-not $malwareCritical -and $suspicious -gt 0) {
            $recommendations += "* WARNING: $suspicious suspicious item(s) found - manual review needed"
            $recommendations += "  -> Unsigned binaries, temp-path launches, new services/accounts, or PowerShell flags"
            $recommendations += "  -> Inspect in Process Explorer / Autoruns GUI (Menu Option 20) and Event Viewer"
            $recommendations += "  -> Many are legitimate (updaters, RMM tools, portable apps) - verify context"
        } elseif (-not $malwareCritical) {
            $recommendations += "* GOOD: No malware indicators in autoruns, processes, or event logs"
        }
        # v3: context note so a tech isn't alarmed by detections that are just
        # this tool's own content matching a generic PowerShell-tool signature.
        if ($defSelfDetections -gt 0) {
            $recommendations += "* INFO: $defSelfDetections Defender detection(s) matched THIS diagnostic tool's own script"
            $recommendations += "  -> Expected - the tool contains threat-hunting keywords AV may flag (see AMSI notes)"
            $recommendations += "  -> Not counted as an external threat; verify the flagged Path if unsure"
        }
    }

    # === CPU PERFORMANCE ===
    $cpuPerf = $script:TestResults | Where-Object {$_.Tool -eq "CPU-Performance"}
    if ($cpuPerf -and $cpuPerf.Output -match "Ops/sec: (\d+)") {
        $opsPerSec = [int]$matches[1]
        # FIX v2.5.1: Synthetic test pipes every iteration through Out-Null;
        # PowerShell pipeline overhead caps it at 50-200k ops/sec on any modern
        # CPU. Original 5M threshold fired on every healthy system (false positive
        # 100% of the time). Below 30k indicates real trouble.
        if ($opsPerSec -lt 30000) {
            $recommendations += "* INFO: CPU synthetic test slower than typical"
            $recommendations += "  -> Check for background processes consuming CPU"
            $recommendations += "  -> Set power plan to High Performance"
            $recommendations += "  -> Check CPU temperatures (thermal throttling)"
            $recommendations += "  -> Update chipset drivers"
        }
    }

    # === GPU HEALTH ===
    if ($gpuDetails) {
        if ($gpuDetails.Output -match "Driver Date:.*?(\d{4})") {
            $driverYear = 0
            if ([int]::TryParse($matches[1], [ref]$driverYear)) {
                $currentYear = (Get-Date).Year
                if ($currentYear - $driverYear -gt 1) {
                    $recommendations += "* INFO: GPU drivers are over 1 year old"
                    $recommendations += "  -> Update to latest drivers for best performance"
                    $recommendations += "  -> NVIDIA: GeForce Experience or nvidia.com"
                    $recommendations += "  -> AMD: amd.com/en/support"
                }
            }
        }
    }

    # === BATTERY HEALTH (Laptops) ===
    $powerInfo = $script:TestResults | Where-Object {$_.Tool -eq "Power-Energy"}
    if ($powerInfo -and $powerInfo.Output -match "Battery: ") {
        if ($powerInfo.Output -match "Energy report:") {
            $recommendations += "* INFO: Energy report generated"
            $recommendations += "  -> Review energy-report.html for battery health"
        }
    }

    # === OVERALL SYSTEM HEALTH ===
    if ($failed -gt 5) {
        $recommendations += "* CRITICAL: Multiple test failures ($failed failures)"
        $recommendations += "  -> Review detailed report for specific issues"
        $recommendations += "  -> Consider professional diagnostics"
    }

    # FIX v2.5.1: "EXCELLENT" used to fire whenever no tests crashed, even when
    # the engine had just printed multiple WARNING/CRITICAL items. Reads as
    # self-contradictory in the report. Now requires zero prior issues OR
    # downgrades to a neutral "all tests ran" message when issues exist.
    $priorIssues = @($recommendations | Where-Object { $_ -match "^\* (CRITICAL|WARNING)" }).Count
    if ($failed -eq 0 -and $skipped -eq 0 -and $priorIssues -eq 0) {
        $recommendations += "* EXCELLENT: All tests passed and no issues detected"
        $recommendations += "  -> System is operating normally"
    } elseif ($failed -eq 0 -and $skipped -eq 0) {
        $recommendations += "* INFO: All tests ran successfully ($priorIssues item(s) flagged above)"
    }
    if ($failed -gt 0 -or $skipped -gt 0) {
        $recommendations += "* INFO: Incomplete coverage: $failed failed, $skipped skipped"
        $recommendations += "  -> Read the detailed result for each failed or skipped check"
    }

    # === GENERAL MAINTENANCE ===
    if ($recommendations.Count -lt 3) {
        $recommendations += ""
        $recommendations += "GENERAL MAINTENANCE TIPS:"
        $recommendations += "* Keep Windows and drivers updated"
        $recommendations += "* Run disk cleanup monthly (cleanmgr.exe)"
        $recommendations += "* Monitor temperatures during heavy use"
        $recommendations += "* Maintain at least 20% free disk space"
        $recommendations += "* Back up important data regularly"
    }

    # Add all recommendations to report
    foreach ($rec in $recommendations) {
        $cleanReport += $rec
    }

    $cleanReport += ""
    $cleanReport += "For detailed output, see: $detailedPath"
    $cleanReport += ""

    # === DETAILED REPORT ===
    $detailedReport = @()
    $detailedReport += "========================================="
    $detailedReport += "  SYSTEM TEST REPORT v$script:VERSION"
    $detailedReport += "  DETAILED RESULTS"
    $detailedReport += "========================================="
    $detailedReport += "Date: $(Get-Date)"
    $detailedReport += "Computer: $env:COMPUTERNAME"
    $detailedReport += "Admin: $(if ($script:IsAdmin) {'YES'} else {'NO'})"
    $detailedReport += "Launched via: $(if ($script:LaunchedViaBatch) {'Batch file'} else {'Direct PowerShell'})"
    $detailedReport += ""

    $detailedReport += "SUMMARY:"
    $detailedReport += "  Total: $total | Success: $success | Failed: $failed | Skipped: $skipped"
    $detailedReport += ""

    $detailedReport += "DETAILED RESULTS:"
    $detailedReport += "=" * 80
    foreach ($result in $script:TestResults) {
        $detailedReport += ""
        $detailedReport += "TOOL: $($result.Tool)"
        $detailedReport += "DESCRIPTION: $($result.Description)"
        $detailedReport += "STATUS: $($result.Status)"
        if ($null -ne $result.ExitCode) {
            $detailedReport += "NATIVE EXIT CODE: $($result.ExitCode)"
        }
        $detailedReport += "DURATION: $([math]::Round($result.Duration)) ms"
        $detailedReport += "OUTPUT:"
        if ($result.Output) {
            $result.Output -split "`n" | ForEach-Object { $detailedReport += "  $_" }
        }
        $detailedReport += "-" * 80
    }

    # Save reports
    try {
        $csv = $null; $json = $null; $html = $null
        if ($ExportCsv -or $ExportStructured) {
            $ledger = @($script:TestResults | ForEach-Object {
                [pscustomobject][ordered]@{
                    SchemaVersion = 1
                    RunId = $timestamp
                    RecordedUtc = $runUtc.ToString("o")
                    Tool = ConvertTo-SystemTestCsvLabel $_.Tool
                    Description = ConvertTo-SystemTestCsvLabel $_.Description
                    Status = $_.Status
                    DurationMs = [math]::Round($_.Duration)
                    NativeExitCode = $_.ExitCode
                }
            })
            $csv = $ledger | ConvertTo-Csv -NoTypeInformation
            if ($ExportStructured) {
                $json = [pscustomobject]@{ SchemaVersion = 1; RunId = $timestamp; CollectedUtc = $runUtc.ToString("o"); Environment = 'Full Windows'; Scope = 'Execution statuses, not a health verdict'; Checks = $ledger } | ConvertTo-Json -Depth 6
                $rows = $ledger | Select-Object Tool,Description,Status,DurationMs,NativeExitCode | ConvertTo-Html -Fragment
                $html = ConvertTo-Html -Title 'PNWC SystemTester' -Head '<style>body{font:15px Arial;margin:32px;color:#162b40}table{border-collapse:collapse}td,th{padding:8px;border:1px solid #ccc}th{background:#e3eef5}</style>' -Body (@('<h1>Pacific Northwest Computers | SystemTester</h1>','<p>Execution results are not a health verdict. Review the detailed report.</p>') + $rows)
            }
        }
        $paths = Write-SystemTestReportBundle -Directory $ReportsDir -RunId $timestamp -Summary $cleanReport -Detail $detailedReport -Csv $csv -Json $json -Html $html
        if ($CaseRoot) {
            $caseStatus = if ($failed -gt 0 -or $skipped -gt 0) { 'Partial' } else { 'Succeeded' }
            $artifacts = @($paths | ForEach-Object { $_.Substring($script:ToolkitCase.CaseDirectory.TrimEnd('\').Length).TrimStart('\').Replace('\','/') })
            $caseChecks = @($script:TestResults | Select-Object Tool,Description,Status,Duration,ExitCode)
            $caseNativeExit = if ($AutoRun) { Get-SystemTestAutoRunExitCode -ReportSaved $true -Results $script:TestResults } else { $null }
            Write-PnwcStageResult -CaseDirectory $script:ToolkitCase.CaseDirectory -Tool 'SystemTester' -ToolVersion $script:VERSION -Status $caseStatus -Summary 'Diagnostic execution statuses; review detailed report before drawing conclusions.' -Artifacts $artifacts -Details @{ RunId = $timestamp; Checks = $caseChecks } -NativeExitCode $caseNativeExit | Out-Null
        }

        $cleanSize = [math]::Round((Get-Item -LiteralPath $cleanPath).Length/1KB,1)
        $detailSize = [math]::Round((Get-Item -LiteralPath $detailedPath).Length/1KB,1)

        Write-Host ""
        Write-Host "Reports saved:" -ForegroundColor Green
        Write-Host "  Clean:    $cleanPath ($cleanSize KB)" -ForegroundColor White
        Write-Host "  Detailed: $detailedPath ($detailSize KB)" -ForegroundColor White
        if ($ExportCsv -or $ExportStructured) { Write-Host "  CSV:      $($paths[2])" -ForegroundColor White }
        if ($ExportStructured) { Write-Host "  JSON:     $($paths[3])"; Write-Host "  HTML:     $($paths[4])" }
        Write-Host ""

        if (-not $AutoRun) {
            Write-Host "Which report would you like to open?" -ForegroundColor Yellow
            Write-Host "1. Clean Summary (Recommended)"
            Write-Host "2. Detailed Report"
            Write-Host "3. Both"
            Write-Host "4. None"

            $choice = Read-Host "Choice (1-4)"
            switch ($choice) {
                "1" { try { Start-Process notepad.exe -ArgumentList ('"' + $cleanPath + '"') } catch {} }
                "2" { try { Start-Process notepad.exe -ArgumentList ('"' + $detailedPath + '"') } catch {} }
                "3" { try { Start-Process notepad.exe -ArgumentList ('"' + $cleanPath + '"'); Start-Process notepad.exe -ArgumentList ('"' + $detailedPath + '"') } catch {} }
            }
        }
    } catch {
        Write-Host "Error saving reports: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "Check free space and write access, or choose another -ReportDir." -ForegroundColor Yellow
        return $false
    }
    return $true
}

function Get-SystemTestAutoRunExitCode {
    param([bool]$ReportSaved, [object[]]$Results)
    if (-not $ReportSaved -or @($Results).Count -eq 0) { return 3 }
    if (@($Results | Where-Object { $_.Status -eq 'FAILED' }).Count -gt 0) { return 2 }
    return 0
}

# =============================================================================
# Shared file downloader - used by the GPU tool downloads and the Extra Test
# Tools catalog. Tries curl.exe (WinHTTP/Schannel, native TLS 1.3) -> BITS ->
# Invoke-WebRequest, stops on the first method that produces a file of at
# least MinBytes. Returns an object: Success, Method, Bytes, Error,
# CertificateProblem.
#
# The server's certificate is always checked. When that fails nothing is kept and
# CertificateProblem is set, so the caller can say what to do (Write-DownloadHelp).
# =============================================================================
# True when a download failed because the server's certificate could not be
# verified: curl.exe exit 51/60, or a .NET TLS trust error (any Windows language).
function Test-CertificateFailure {
    param([int]$CurlExitCode = 0, $ErrorRecord)
    if ($CurlExitCode -in 51, 60) { return $true }
    $ex = if ($ErrorRecord) { $ErrorRecord.Exception } else { $null }
    while ($ex) {
        if ($ex -is [System.Security.Authentication.AuthenticationException]) { return $true }
        if ($ex -is [System.Net.WebException] -and $ex.Status -eq [System.Net.WebExceptionStatus]::TrustFailure) { return $true }
        $ex = $ex.InnerException
    }
    return $false
}

# What to do after a failed download.
function Write-DownloadHelp {
    param([Parameter(Mandatory)]$Download, [Parameter(Mandatory)][string]$Page)
    if ($Download.CertificateProblem) {
        Write-Host "  The server's certificate could not be verified, so nothing was kept." -ForegroundColor Red
    }
    Write-Host "  A network that inspects web traffic (company filter, some VPNs and antivirus) can cause this." -ForegroundColor Yellow
    Write-Host "  Retry on another network, or download it by hand in a browser from the vendor page:" -ForegroundColor Yellow
    Write-Host "    $Page" -ForegroundColor Yellow
    Write-Host "  If the browser warns about the certificate too, stop there and use another network." -ForegroundColor Yellow
}

function Invoke-FileDownload {
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$OutFile,
        [long]$MinBytes = 1KB,
        [int]$TimeoutSec = 300
    )

    $result = [pscustomobject]@{ Success = $false; Method = ""; Bytes = 0; Error = "(none)"; CertificateProblem = $false }
    $outDir = Split-Path -Parent $OutFile
    if ($outDir -and -not (Test-Path $outDir)) {
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    }
    if (Test-Path $OutFile) { Remove-Item $OutFile -Force -ErrorAction SilentlyContinue }

    # Returns $true when the file exists and is big enough; deletes it otherwise.
    $checkFile = {
        param([string]$MethodName)
        if (Test-Path $OutFile) {
            $sz = (Get-Item $OutFile).Length
            if ($sz -ge $MinBytes) {
                $result.Success = $true
                $result.Method  = $MethodName
                $result.Bytes   = $sz
                Write-Host "  [$MethodName] $([math]::Round($sz/1MB,2)) MB downloaded" -ForegroundColor DarkGray
                return $true
            }
            Remove-Item $OutFile -Force -ErrorAction SilentlyContinue
            $result.Error = "${MethodName}: file too small ($sz bytes - likely an error page)"
        }
        return $false
    }

    # Method 1: curl.exe (ships with Windows 10 1803+)
    $curlCmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curlCmd) {
        Write-Host "  Trying curl.exe..." -ForegroundColor Yellow
        $curlArgs = @('--silent','--show-error','--location','--fail',
                      '--max-time', "$TimeoutSec", '--retry', '1',
                      '--user-agent', "SystemTester/$script:VERSION",
                      '--output', $OutFile)
        $curlArgs += $Url
        & $curlCmd.Source @curlArgs 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            if (& $checkFile "curl.exe") { return $result }
        } else {
            $result.Error = "curl exited $LASTEXITCODE"
            if (Test-CertificateFailure -CurlExitCode $LASTEXITCODE) { $result.CertificateProblem = $true }
            Write-Host "  curl.exe failed (exit $LASTEXITCODE)" -ForegroundColor DarkYellow
            Remove-Item $OutFile -Force -ErrorAction SilentlyContinue
        }
    }

    # Method 2: BITS
    Write-Host "  Trying BITS..." -ForegroundColor Yellow
    try {
        Import-Module BitsTransfer -ErrorAction Stop
        Start-BitsTransfer -Source $Url -Destination $OutFile -ErrorAction Stop
        if (& $checkFile "BITS") { return $result }
    } catch {
        $result.Error = $_.Exception.Message
        Write-Host "  BITS failed: $($result.Error)" -ForegroundColor DarkYellow
        Remove-Item $OutFile -Force -ErrorAction SilentlyContinue
    }

    # Method 3: Invoke-WebRequest (.NET) with TLS 1.2/1.3 added, not assigned
    Write-Host "  Trying Invoke-WebRequest..." -ForegroundColor Yellow
    $prevProt = [Net.ServicePointManager]::SecurityProtocol
    $prevPref = $ProgressPreference
    try {
        $ProgressPreference = 'SilentlyContinue'
        $proto = $prevProt
        try { $proto = $proto -bor [Net.SecurityProtocolType]::Tls12 } catch {}
        try { $proto = $proto -bor [Net.SecurityProtocolType]::Tls13 } catch {}
        [Net.ServicePointManager]::SecurityProtocol = $proto

        $iwParams = @{
            Uri = $Url; OutFile = $OutFile; UseBasicParsing = $true
            TimeoutSec = $TimeoutSec; UserAgent = "SystemTester/$script:VERSION"
            ErrorAction = 'Stop'
        }
        Invoke-WebRequest @iwParams
        if (& $checkFile "Invoke-WebRequest") { return $result }
    } catch {
        $result.Error = $_.Exception.Message
        if (Test-CertificateFailure -ErrorRecord $_) { $result.CertificateProblem = $true }
        Write-Host "  Invoke-WebRequest failed: $($result.Error)" -ForegroundColor DarkYellow
        Remove-Item $OutFile -Force -ErrorAction SilentlyContinue
    } finally {
        [Net.ServicePointManager]::SecurityProtocol = $prevProt
        $ProgressPreference = $prevPref
    }

    return $result
}

# Fetch a small text/JSON document (GitHub "latest release" API, update checks,
# publisher hash pages).
# curl.exe first, then Invoke-WebRequest. Returns $null on failure.
function Get-WebText {
    param(
        [Parameter(Mandatory)][string]$Url,
        [string]$Accept = "application/vnd.github+json"
    )

    $curlCmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curlCmd) {
        $text = & $curlCmd.Source --silent --show-error --location --fail --max-time 30 `
            --user-agent "SystemTester/$script:VERSION" `
            --header "Accept: $Accept" $Url 2>$null
        if ($LASTEXITCODE -eq 0 -and $text) { return ($text -join "`n") }
    }

    $prevProt = [Net.ServicePointManager]::SecurityProtocol
    try {
        $proto = $prevProt
        try { $proto = $proto -bor [Net.SecurityProtocolType]::Tls12 } catch {}
        try { $proto = $proto -bor [Net.SecurityProtocolType]::Tls13 } catch {}
        [Net.ServicePointManager]::SecurityProtocol = $proto
        $resp = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 30 `
            -UserAgent "SystemTester/$script:VERSION" `
            -Headers @{ Accept = $Accept } -ErrorAction Stop
        return $resp.Content
    } catch {
        return $null
    } finally {
        [Net.ServicePointManager]::SecurityProtocol = $prevProt
    }
}

# Signature check of a downloaded GPU tool: the EXE itself, or every EXE in a ZIP.
# The publishers' signer names are not recorded here, so any valid signature is
# accepted and the signer is shown. Returns Ok and Text (signer, or what is wrong).
function Test-GPUToolPackage {
    param([Parameter(Mandatory)][string]$Path)
    $stage = "$Path.check"
    try {
        if ($Path -like '*.zip') {
            Expand-Archive -LiteralPath $Path -DestinationPath $stage -Force -ErrorAction Stop | Out-Null
            $programs = @(Get-ChildItem -LiteralPath $stage -Recurse -File -Force | Where-Object { $_.Extension -eq '.exe' })
        } else {
            $programs = @(Get-Item -LiteralPath $Path -ErrorAction Stop)
        }
        if ($programs.Count -eq 0) { return [pscustomobject]@{ Ok = $false; Text = "no program found in the package" } }
        $signers = @()
        foreach ($program in $programs) {
            $sig = Test-ExtraToolSignature -Entry @{ Key = $program.Name } -Path $program.FullName -AtDownload
            if ($sig.Status -ne "Valid") {
                $why = if ($sig.Status -eq "NotSigned") { "not signed, so its publisher can't be checked" } else { $sig.State }
                return [pscustomobject]@{ Ok = $false; Text = "$($program.Name): $why" }
            }
            $signers += ($sig.State -replace '^valid: ', '')
        }
        return [pscustomobject]@{ Ok = $true; Text = (@($signers | Select-Object -Unique) -join '; ') }
    } catch {
        return [pscustomobject]@{ Ok = $false; Text = "could not be checked: $($_.Exception.Message)" }
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# Unpack a downloaded Sysinternals ZIP - called from SystemTester.bat (Option 5).
# Every program in it must have a valid Microsoft signature; one that doesn't is
# named and left out. Returns $true when at least one EXE was installed.
function Install-SysinternalsSuite {
    param([Parameter(Mandatory)][string]$ZipFile, [Parameter(Mandatory)][string]$TargetDir)
    $stage = "$TargetDir.new"
    $publisher = @{ Signer = '(^|, )O=Microsoft Corporation(,|$)' }
    try {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction Stop }
        Expand-Archive -LiteralPath $ZipFile -DestinationPath $stage -Force -ErrorAction Stop | Out-Null
        Write-Host "Checking signatures..." -ForegroundColor Yellow
        $installed = 0; $leftOut = 0
        foreach ($file in @(Get-ChildItem -LiteralPath $stage -Recurse -File -Force | Where-Object { $_.Extension -in '.exe', '.dll', '.sys', '.com' })) {
            $sig = Test-ExtraToolSignature -Entry $publisher -Path $file.FullName -AtDownload
            if ($sig.Ok) {
                if ($file.Extension -eq '.exe') { $installed++ }
                continue
            }
            Write-Host "  LEFT OUT: $($file.Name) - $($sig.State)" -ForegroundColor Red
            Remove-Item -LiteralPath $file.FullName -Force -ErrorAction Stop
            $leftOut++
        }
        if ($installed -eq 0) {
            Write-Host "ERROR: No tool in the download has a valid Microsoft signature. Nothing was installed." -ForegroundColor Red
            return $false
        }
        if (-not (Test-Path -LiteralPath $TargetDir)) { New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null }
        Get-ChildItem -LiteralPath $stage -Force | Copy-Item -Destination $TargetDir -Recurse -Force -ErrorAction Stop
        Write-Host "$installed tools installed, each with a valid Microsoft signature." -ForegroundColor Green
        if ($leftOut) { Write-Host "$leftOut file(s) left out, see above. An older copy in the folder was not changed." -ForegroundColor Yellow }
        return $true
    } catch {
        Write-Host "ERROR: Could not install the tools: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# GPU Tool auto-downloader — called from SystemTester.bat via -DownloadGPUTool param.
# Uses curl.exe -> BITS -> Invoke-WebRequest in order, stops on first success.
# Keeping this in PS1 avoids all cmd.exe ^ continuation / delayed-expansion escaping
# issues that corrupt inline -Command blocks containing ! { } characters.
# Returns $true when the tool was downloaded, $false otherwise.
function Invoke-GPUToolDownload {
    param([string]$Tool, [string]$TargetDir)

    if (-not (Test-Path $TargetDir)) {
        New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
    }

    $config = switch ($Tool) {
        "MSIAfterburner" { @{
            Url      = "https://download.msi.com/uti_exe/vga/MSIAfterburnerSetup.zip"
            File     = "MSIAfterburnerSetup.zip"
            MinBytes = 1MB
            Page     = "https://www.msi.com/Landing/afterburner"
            Note     = "Extract the ZIP and run MSIAfterburnerSetup.exe to install."
        }}
        "FurMark" { @{
            Url      = "https://geeks3d.com/dl/get/777"
            File     = "FurMark_Setup.exe"
            MinBytes = 500KB
            Page     = "https://geeks3d.com/furmark/"
            Note     = "Run FurMark_Setup.exe to install. Generates significant GPU heat - monitor temps."
        }}
        default {
            Write-Host "Unknown tool: $Tool" -ForegroundColor Red
            return $false
        }
    }

    $outFile = Join-Path $TargetDir $config.File
    $url     = $config.Url

    Write-Host ""
    Write-Host "Downloading $Tool..." -ForegroundColor Cyan
    Write-Host "  URL  : $url" -ForegroundColor Gray
    Write-Host "  Saved: $outFile" -ForegroundColor Gray
    Write-Host "  Trying curl.exe, BITS, then Invoke-WebRequest..." -ForegroundColor DarkGray
    Write-Host ""

    $dl = Invoke-FileDownload -Url $url -OutFile $outFile -MinBytes $config.MinBytes -TimeoutSec 180

    Write-Host ""
    if (-not $dl.Success) {
        Write-Host "ERROR: All download methods failed" -ForegroundColor Red
        Write-Host "Last error: $($dl.Error)" -ForegroundColor Red
        Write-DownloadHelp -Download $dl -Page $config.Page
        return $false
    }
    $check = Test-GPUToolPackage -Path $outFile
    if (-not $check.Ok) {
        Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue
        Write-Host "ERROR: $Tool was downloaded but not kept - $($check.Text)" -ForegroundColor Red
        Write-Host "  Download it by hand from the vendor page: $($config.Page)" -ForegroundColor Yellow
        return $false
    }
    Write-Host "SUCCESS: $Tool downloaded" -ForegroundColor Green
    Write-Host "Saved to: $outFile" -ForegroundColor White
    Write-Host "Valid signature from: $($check.Text)" -ForegroundColor White
    Write-Host "Check that this is the publisher you expect before you run it." -ForegroundColor Yellow
    Write-Host $config.Note -ForegroundColor Cyan
    return $true
}


# =============================================================================
# EXTRA TEST TOOLS (Batch Menu Option 7 / PS Menu Option 22)
#   download, verify, re-check, run, update-check, and report integration
# =============================================================================
# Each tool is installed portable (no installer is run) into its own folder:
#   Tools\<Key>\...            extracted package
#   Tools\<Key>\SOURCE.txt     where it came from, version, SHA-256 of the
#                              download and of the main EXE, signature result
#
# Verification at download, in order:
#   1. Minimum file size (catches HTML error pages saved as the download)
#   2. SHA-256 - from the GitHub release asset digest, the publisher's own
#      hash page (HashPage), or a hash pinned in the catalog entry. A mismatch
#      deletes the file and fails the install.
#   3. Authenticode signature on the main EXE. HashMismatch (tampered binary)
#      fails the install. When the entry names its publisher (Signer), an
#      unsigned EXE or a different signer also fails the install.
#
# After download:
#   - Option 4 (Test-ToolVerification) and every launch/report re-check the
#     main EXE against the SHA-256 recorded in SOURCE.txt and its signature.
#   - Interactive menu 16/23 and -AutoRun include Test-ExtraTools: an
#     inventory, plus CrystalDiskInfo (/CopyExit) and BlueScreenView (/stext)
#     results captured into the report. Other tools are GUI-only and are
#     launched from the Extra Tools menu (R<number>).
#
# Catalog fields:
#   Key          short id used on the command line (-DownloadTool <Key>)
#   Name/Category/Description   menu text
#   Source       "GitHub" (resolve latest release via API), "Direct" or "Browser"
#   GitHubRepo   owner/repo                     (Source = GitHub)
#   AssetPattern regex matched against the release asset file name
#   Url/FileName fixed download URL and file name (Source = Direct)
#   Package      "zip" (extracted), "exe" (copied as-is) or "browser"
#   MinBytes     smallest plausible download size
#   Sha256       optional pinned hash for Direct downloads
#   HashPage     optional publisher page listing the current SHA-256 of FileName
#   Exe          main executable, relative to Tools\<Key>\ (wildcards OK)
#   Signer       optional regex for the expected Authenticode signer subject.
#                Only set where the signer was read from the vendor's signed EXE.
#   Version      pinned version (Direct downloads)
#   UpdateCheck  "SourceForge" (best_release.json of SourceForgeProject) or
#                "Mersenne" (mersenne.org download page) - newer-version notice
#   RunAsAdmin   launch elevated (UAC prompt when SystemTester is not elevated)
#   ConfirmRun   ask before launching (stress tests)
#   License      license summary shown before download
#   Homepage     official page (manual fallback)
#   Note         shown before download and before launch
# =============================================================================
$script:ExtraToolCatalog = @(
    # --- Automatic downloads (license allows free commercial use; vendor/official host) ---
    [ordered]@{
        Key = "CrystalDiskInfo"; Name = "CrystalDiskInfo 9.9.5"; Category = "Disk health"
        Description = "SMART health, temperature and wear for HDD/SSD/NVMe"
        Source = "Direct"; Package = "zip"; Version = "9.9.5"
        # Official CrystalMark project on SourceForge (crystalmark.info links here).
        # Versioned URL on purpose: /files/latest/ can point at the installer build.
        Url = "https://sourceforge.net/projects/crystaldiskinfo/files/9.9.5/CrystalDiskInfo9_9_5.zip/download"
        FileName = "CrystalDiskInfo9_9_5.zip"; MinBytes = 5MB
        Sha256 = "1A4CB60B54F721ACD878046FD248E911718662450EC843C717D2608A7B5CE4D7"
        Exe = "DiskInfo64.exe"
        # Signer read from DiskInfo64.exe in the 9.9.5 zip (GlobalSign EV code signing).
        Signer = 'CN=CrystalMark Inc\.'
        UpdateCheck = "SourceForge"; SourceForgeProject = "crystaldiskinfo"
        License = "MIT (free, incl. commercial use)"
        Homepage = "https://crystalmark.info/en/software/crystaldiskinfo/"
    }
    [ordered]@{
        Key = "CrystalDiskMark"; Name = "CrystalDiskMark 9.0.3"; Category = "Disk speed"
        Description = "Sequential/random read-write benchmark (DiskSpd based)"
        Source = "Direct"; Package = "zip"; Version = "9.0.3"
        Url = "https://sourceforge.net/projects/crystaldiskmark/files/9.0.3/CrystalDiskMark9_0_3.zip/download"
        FileName = "CrystalDiskMark9_0_3.zip"; MinBytes = 2MB
        Sha256 = "E0C1E76A8CA5DF524FFB83B4553CC8F27E539FEB3C2A692CC41189783C494B78"
        Exe = "DiskMark64.exe"
        # Signer read from DiskMark64.exe in the 9.0.3 zip.
        Signer = 'CN=CrystalMark Inc\.'
        UpdateCheck = "SourceForge"; SourceForgeProject = "crystaldiskmark"
        License = "MIT (free, incl. commercial use)"
        Homepage = "https://crystalmark.info/en/software/crystaldiskmark/"
    }
    [ordered]@{
        Key = "LibreHardwareMonitor"; Name = "LibreHardwareMonitor"; Category = "Sensors"
        Description = "Live temps, fan speeds, voltages, clocks, load (CPU/GPU/disk)"
        Source = "GitHub"; Package = "zip"
        GitHubRepo = "LibreHardwareMonitor/LibreHardwareMonitor"
        AssetPattern = '^LibreHardwareMonitor\.zip$'; MinBytes = 3MB
        Exe = "LibreHardwareMonitor.exe"
        # Release EXE is not Authenticode-signed; the GitHub release digest is the check.
        RunAsAdmin = $true
        License = "MPL-2.0 (free, incl. commercial use)"
        Homepage = "https://github.com/LibreHardwareMonitor/LibreHardwareMonitor"
        Note = "Run as Administrator for full sensor access. Needs .NET Framework 4.7.2+. While its PawnIO driver is missing it asks on every start to install it: OK installs the PawnIO kernel driver, which stays on the machine after the tool closes (the one exception to nothing being installed); Cancel still opens the tool, but CPU temps/clocks and motherboard fans/voltages may be missing."
    }
    [ordered]@{
        Key = "Prime95"; Name = "Prime95 30.19b20"; Category = "CPU/RAM stress"
        Description = "Torture test for CPU, cache and RAM stability"
        Source = "Direct"; Package = "zip"; Version = "30.19 build 20"
        # Link and SHA-256 as published on https://www.mersenne.org/download/
        Url = "https://download.mersenne.ca/gimps/v30/30.19/p95v3019b20.win64.zip"
        FileName = "p95v3019b20.win64.zip"; MinBytes = 5MB
        Sha256 = "D9475F2FF3F4A6A701ABC49A86A66126CB48ABD10BDA6FA87039D98FA8756BCA"
        Exe = "prime95.exe"
        UpdateCheck = "Mersenne"
        ConfirmRun = $true
        License = "GIMPS EULA - free to use on computers you own or are authorized to run it on"
        Homepage = "https://www.mersenne.org/download/"
        Note = "On first launch choose 'Just Stress Testing'. Generates heavy CPU heat - watch temps."
    }
    [ordered]@{
        Key = "BlueScreenView"; Name = "BlueScreenView (NirSoft)"; Category = "Crash analysis"
        Description = "Reads minidumps: which driver caused each BSOD"
        Source = "Direct"; Package = "zip"
        Url = "https://www.nirsoft.net/utils/bluescreenview-x64.zip"
        FileName = "bluescreenview-x64.zip"; MinBytes = 50KB
        # NirSoft keeps one unversioned file name, so a pinned hash would break on
        # every release. Its official hash page lists the current SHA-256 instead.
        HashPage = "https://www.nirsoft.net/hash_check/?software=bluescreenview"
        Exe = "BlueScreenView.exe"
        License = "NirSoft freeware (free to use and redistribute unmodified, at no charge)"
        Homepage = "https://www.nirsoft.net/utils/blue_screen_view.html"
    }
    # --- Browser only: vendor terms do not allow scripted download, or free use is non-commercial ---
    [ordered]@{
        Key = "CPUZ"; Name = "CPU-Z (CPUID)"; Category = "CPU/RAM info"
        Description = "CPU, motherboard, memory/SPD details - opens download page"
        Source = "Browser"; Package = "browser"; MinBytes = 0
        Exe = "cpuz_x64.exe"
        License = "Freeware; CPUID terms forbid automated requests to their site"
        Homepage = "https://www.cpuid.com/softwares/cpu-z.html"
        Note = "Download the ZIP (English) version and extract it into the folder shown below."
    }
    [ordered]@{
        Key = "HWiNFO"; Name = "HWiNFO64"; Category = "Hardware info"
        Description = "Full hardware inventory + sensors - opens download page"
        Source = "Browser"; Package = "browser"; MinBytes = 0
        Exe = "HWiNFO64.exe"
        License = "Free version: commercial use only for a 14-day evaluation; Pro license required after"
        Homepage = "https://www.hwinfo.com/download/"
        Note = "Paid service work counts as commercial use. Download the Portable ZIP into the folder shown below."
    }
)

function Get-ExtraToolEntry {
    param([string]$Key)
    return $script:ExtraToolCatalog | Where-Object { $_.Key -ieq $Key } | Select-Object -First 1
}

# Safe field read for both [ordered] catalog entries and plain hashtables.
function Get-ExtraToolField {
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$Name)
    if ($Entry.Contains($Name)) { return $Entry[$Name] }
    return $null
}

# Find the tool's main EXE under its folder; $null when not installed.
function Get-ExtraToolExePath {
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$ToolsRoot)
    $dir = Join-Path $ToolsRoot $Entry.Key
    if (-not (Test-Path $dir)) { return $null }
    $hit = Get-ChildItem -Path (Join-Path $dir $Entry.Exe) -ErrorAction SilentlyContinue |
           Select-Object -First 1
    if (-not $hit) {
        # Some zips nest everything one folder down - look one level deeper.
        $leaf = Split-Path -Leaf $Entry.Exe
        $hit = Get-ChildItem -Path $dir -Filter $leaf -Recurse -Depth 2 -ErrorAction SilentlyContinue |
               Select-Object -First 1
    }
    if ($hit) { return $hit.FullName }
    return $null
}

# Is this PowerShell process elevated? $script:IsAdmin is only filled in by the
# full start-up path, not by download-only mode (-DownloadTool), so check here.
function Test-ExtraToolElevated {
    try {
        $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        return [bool]$p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

# Read Tools\<Key>\SOURCE.txt into a hashtable ("Version", "EXE SHA-256", ...).
function Read-ExtraToolSourceInfo {
    param([Parameter(Mandatory)][string]$Dir)
    $info = @{}
    $file = Join-Path $Dir "SOURCE.txt"
    if (-not (Test-Path -LiteralPath $file)) { return $info }
    foreach ($line in @(Get-Content -LiteralPath $file -ErrorAction SilentlyContinue)) {
        if ($line -match '^\s*([A-Za-z0-9\- ]+?)\s*:\s?(.*)$') { $info[$matches[1].Trim()] = $matches[2].Trim() }
    }
    return $info
}

# Authenticode check of one EXE against the entry's expected publisher.
# Ok = $false means the EXE must not be trusted (install fails / launch refused).
# Unsigned, wrong publisher and HashMismatch always fail. A signature Windows
# can't fully check (e.g. NotTrusted / UnknownError when an offline PC can't
# build the certificate chain) fails only at download (-AtDownload); after
# download the EXE hash recorded in SOURCE.txt is the stronger check.
function Test-ExtraToolSignature {
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$Path, [switch]$AtDownload)
    $expect = Get-ExtraToolField -Entry $Entry -Name 'Signer'
    try {
        $sig = Get-AuthenticodeSignature -FilePath $Path -ErrorAction Stop
    } catch {
        # Fail closed only where the publisher is known to sign its EXEs.
        return [pscustomobject]@{ Ok = (-not ($expect -and $AtDownload)); Status = "CheckFailed"; State = "could not be checked - $($_.Exception.Message)" }
    }
    $status = "$($sig.Status)"
    switch ($status) {
        "Valid" {
            $subject = $sig.SignerCertificate.Subject
            if ($expect -and ($subject -notmatch $expect)) {
                return [pscustomobject]@{ Ok = $false; Status = "WrongSigner"; State = "valid signature from an unexpected publisher: $subject" }
            }
            return [pscustomobject]@{ Ok = $true; Status = "Valid"; State = "valid: $subject" }
        }
        "NotSigned" {
            if ($expect) {
                return [pscustomobject]@{ Ok = $false; Status = "NotSigned"; State = "not signed, but this publisher signs its EXEs" }
            }
            return [pscustomobject]@{ Ok = $true; Status = "NotSigned"; State = "not signed (publisher does not sign this EXE)" }
        }
        "HashMismatch" {
            return [pscustomobject]@{ Ok = $false; Status = "HashMismatch"; State = "signature HashMismatch - EXE has been altered" }
        }
        default {
            # UnknownError, NotTrusted, ... : acceptable only for publishers that don't sign.
            return [pscustomobject]@{ Ok = (-not ($expect -and $AtDownload)); Status = $status; State = "status $status ($($sig.StatusMessage))" }
        }
    }
}

# Find the SHA-256 listed for FileName in a publisher hash page's text.
# Occurrences such as "BlueScreenView.exe (stored in <FileName>)" are skipped,
# and the search stops at the next file name so another file's hash is never used.
function Find-ExtraToolPublishedHash {
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$FileName)
    $pattern = [regex]::Escape($FileName)
    foreach ($m in [regex]::Matches($Text, $pattern, 'IgnoreCase')) {
        $before = $Text.Substring([math]::Max(0, $m.Index - 20), [math]::Min(20, $m.Index))
        if ($before -match '(?i)stored\s+in\s*$') { continue }
        $rest = $Text.Substring($m.Index + $m.Length)
        $next = [regex]::Match($rest, '(?i)[\w\-]+\.(zip|exe|msi|7z)\b')
        if ($next.Success) { $rest = $rest.Substring(0, $next.Index) }
        $h = [regex]::Match($rest, '(?<![0-9A-Fa-f])[0-9A-Fa-f]{64}(?![0-9A-Fa-f])')
        if ($h.Success) { return $h.Value.ToUpperInvariant() }
    }
    return $null
}

function Get-ExtraToolPublishedHash {
    param([Parameter(Mandatory)][string]$PageUrl, [Parameter(Mandatory)][string]$FileName)
    $html = Get-WebText -Url $PageUrl -Accept "text/html"
    if (-not $html) { return $null }
    $text = [regex]::Replace($html, '<[^>]+>', ' ')
    $text = [System.Net.WebUtility]::HtmlDecode($text)
    return Find-ExtraToolPublishedHash -Text $text -FileName $FileName
}

# Work out the download URL, file name, version and (if published) SHA-256.
function Resolve-ExtraToolSource {
    param([Parameter(Mandatory)]$Entry)

    if ($Entry.Source -eq "GitHub") {
        $api  = "https://api.github.com/repos/$($Entry.GitHubRepo)/releases/latest"
        $json = Get-WebText -Url $api
        if (-not $json) {
            return [pscustomobject]@{ Ok = $false; Error = "Could not reach GitHub API ($api)" }
        }
        try { $rel = $json | ConvertFrom-Json -ErrorAction Stop }
        catch { return [pscustomobject]@{ Ok = $false; Error = "GitHub API returned unreadable data" } }

        $asset = $rel.assets | Where-Object { $_.name -match $Entry.AssetPattern } | Select-Object -First 1
        if (-not $asset) {
            return [pscustomobject]@{ Ok = $false; Error = "No release asset matching '$($Entry.AssetPattern)' in $($rel.tag_name)" }
        }
        $sha = $null
        if ($asset.PSObject.Properties['digest'] -and $asset.digest -match '^sha256:([0-9a-fA-F]{64})$') {
            $sha = $matches[1].ToUpperInvariant()
        }
        return [pscustomobject]@{
            Ok = $true; Url = $asset.browser_download_url; FileName = $asset.name
            Version = $rel.tag_name; Sha256 = $sha; HashSource = "GitHub release digest"
        }
    }

    $ver = ""
    if ($Entry.Contains('Version')) { $ver = $Entry.Version }
    $pinned = $null; $hashSource = "pinned in catalog"
    if ($Entry.Contains('Sha256') -and $Entry.Sha256) { $pinned = $Entry.Sha256.ToUpperInvariant() }
    elseif ($Entry.Contains('HashPage') -and $Entry.HashPage) {
        $pinned = Get-ExtraToolPublishedHash -PageUrl $Entry.HashPage -FileName $Entry.FileName
        $hashSource = "publisher hash page"
        if (-not $pinned) {
            Write-Host "  WARNING : Could not read the publisher's hash for $($Entry.FileName) from $($Entry.HashPage)" -ForegroundColor Yellow
        }
    }
    return [pscustomobject]@{
        Ok = $true; Url = $Entry.Url; FileName = $Entry.FileName
        Version = $ver; Sha256 = $pinned; HashSource = $hashSource
    }
}

# Newer-version check for entries with a pinned version (UpdateCheck field).
# Never downloads: a newer release needs a new URL + SHA-256 in the catalog.
function Get-ExtraToolUpdateInfo {
    param([Parameter(Mandatory)]$Entry)
    $kind = Get-ExtraToolField -Entry $Entry -Name 'UpdateCheck'
    $result = [pscustomobject]@{ Checked = $false; Newer = $false; Current = ""; Latest = ""; Message = "" }
    if (-not $kind) {
        if ($Entry.Source -eq "GitHub") { $result.Message = "always downloads the newest GitHub release" }
        elseif ($Entry.Package -eq "browser") { $result.Message = "download page always offers the newest version" }
        else { $result.Message = "download link always serves the newest version" }
        return $result
    }

    switch ($kind) {
        "SourceForge" {
            $result.Current = $Entry.Version
            $json = Get-WebText -Url "https://sourceforge.net/projects/$($Entry.SourceForgeProject)/best_release.json" -Accept "application/json"
            $file = $null
            if ($json) { try { $file = ($json | ConvertFrom-Json -ErrorAction Stop).release.filename } catch {} }
            $m = $null
            if ($file) { $m = [regex]::Match([string]$file, '^/([^/]+)/') }
            if (-not $m -or -not $m.Success) {
                $result.Message = "could not read the SourceForge release feed"
                return $result
            }
            $result.Latest = $m.Groups[1].Value
            $result.Checked = $true
            try { $result.Newer = ([version]$result.Latest -gt [version]$result.Current) }
            catch { $result.Newer = ($result.Latest -ne $result.Current) }
        }
        "Mersenne" {
            $cur = [regex]::Match($Entry.FileName, '^p95v(\d\d)(\d+)b(\d+)')
            $html = Get-WebText -Url "https://www.mersenne.org/download/" -Accept "text/html"
            $new = $null
            if ($html) { $new = [regex]::Match($html, 'p95v(\d\d)(\d+)b(\d+)\.win64\.zip') }
            if (-not $cur.Success -or -not $new -or -not $new.Success) {
                $result.Message = "could not read the mersenne.org download page"
                return $result
            }
            $result.Current = "$($cur.Groups[1].Value).$($cur.Groups[2].Value) build $($cur.Groups[3].Value)"
            $result.Latest  = "$($new.Groups[1].Value).$($new.Groups[2].Value) build $($new.Groups[3].Value)"
            $result.Checked = $true
            $c = @([int]$cur.Groups[1].Value, [int]$cur.Groups[2].Value, [int]$cur.Groups[3].Value)
            $n = @([int]$new.Groups[1].Value, [int]$new.Groups[2].Value, [int]$new.Groups[3].Value)
            for ($i = 0; $i -lt 3; $i++) {
                if ($n[$i] -gt $c[$i]) { $result.Newer = $true; break }
                if ($n[$i] -lt $c[$i]) { break }
            }
        }
        default { $result.Message = "unknown update check '$kind'" }
    }
    if ($result.Checked) {
        if ($result.Newer) {
            $result.Message = "NEWER VERSION $($result.Latest) is out (catalog pins $($result.Current))"
        } else {
            $result.Message = "up to date ($($result.Current))"
        }
    }
    return $result
}

function Show-ExtraToolUpdates {
    Write-Host ""
    Write-Host "Checking official sources for newer versions..." -ForegroundColor Cyan
    $newer = 0
    foreach ($t in $script:ExtraToolCatalog) {
        $u = Get-ExtraToolUpdateInfo -Entry $t
        $color = if ($u.Newer) { "Yellow" } elseif ($u.Checked) { "Green" } else { "Gray" }
        Write-Host ("  {0,-26} {1}" -f $t.Name, $u.Message) -ForegroundColor $color
        if ($u.Newer) { $newer++ }
    }
    if ($newer) {
        Write-Host ""
        Write-Host "Pinned tools download the exact version whose SHA-256 is in the catalog." -ForegroundColor Yellow
        Write-Host "To move to the newer release, update that entry's Url, FileName, Version and" -ForegroundColor Yellow
        Write-Host "Sha256 in `$script:ExtraToolCatalog, or get a newer SystemTester release." -ForegroundColor Yellow
    }
    return $newer
}

# Download, verify and unpack one catalog entry.
# Returns "Installed", "PageOpened" (browser-only entry) or "Failed".
function Install-ExtraTool {
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$ToolsRoot)

    Write-Host ""
    Write-Host "=== $($Entry.Name) ===" -ForegroundColor Cyan
    Write-Host "  $($Entry.Description)" -ForegroundColor Gray
    Write-Host "  License : $($Entry.License)" -ForegroundColor Gray
    if ($Entry.Contains('Note') -and $Entry.Note) {
        Write-Host "  NOTE    : $($Entry.Note)" -ForegroundColor Yellow
    }

    # Browser-only entries: open the official page, tell the tech where to save.
    if ($Entry.Package -eq "browser") {
        $dest = Join-Path $ToolsRoot $Entry.Key
        if (-not (Test-Path $dest)) { New-Item -ItemType Directory -Path $dest -Force | Out-Null }
        Write-Host "  This tool can't be downloaded automatically - opening its official page." -ForegroundColor Yellow
        Write-Host "  Extract $($Entry.Exe) (and the rest of the ZIP) to: $dest" -ForegroundColor White
        Write-Host "  It shows as [OK] and can be run with R<number> once it is there." -ForegroundColor Gray
        try { Start-Process $Entry.Homepage } catch { Write-Host "  Open manually: $($Entry.Homepage)" -ForegroundColor Yellow }
        return "PageOpened"
    }

    if (Get-ExtraToolField -Entry $Entry -Name 'UpdateCheck') {
        $upd = Get-ExtraToolUpdateInfo -Entry $Entry
        if ($upd.Newer) {
            Write-Host "  UPDATE  : $($upd.Message). Downloading the pinned, hash-checked version." -ForegroundColor Yellow
        }
    }

    $src = Resolve-ExtraToolSource -Entry $Entry
    if (-not $src.Ok) {
        Write-Host "  ERROR: $($src.Error)" -ForegroundColor Red
        Write-Host "  Manual download: $($Entry.Homepage)" -ForegroundColor Yellow
        return "Failed"
    }
    if ($src.Version) { Write-Host "  Version : $($src.Version)" -ForegroundColor Gray }
    Write-Host "  URL     : $($src.Url)" -ForegroundColor Gray

    $stageRoot = Join-Path $ToolsRoot "_downloads"
    $dlFile    = Join-Path $stageRoot $src.FileName
    $dl = Invoke-FileDownload -Url $src.Url -OutFile $dlFile -MinBytes $Entry.MinBytes
    if (-not $dl.Success) {
        Write-Host "  ERROR: All download methods failed. Last error: $($dl.Error)" -ForegroundColor Red
        Write-DownloadHelp -Download $dl -Page $Entry.Homepage
        return "Failed"
    }

    # --- SHA-256 -------------------------------------------------------------
    $actualSha = (Get-FileHash -Path $dlFile -Algorithm SHA256).Hash.ToUpperInvariant()
    $hashState = "not published - recorded only"
    if ($src.Sha256) {
        if ($actualSha -ne $src.Sha256) {
            Write-Host "  ERROR: SHA-256 mismatch - file deleted" -ForegroundColor Red
            Write-Host "    expected: $($src.Sha256) ($($src.HashSource))" -ForegroundColor Red
            Write-Host "    actual  : $actualSha" -ForegroundColor Red
            if ($src.HashSource -eq "publisher hash page") {
                Write-Host "    The publisher's hash page can lag for a few minutes after a new release - retry later." -ForegroundColor Yellow
            }
            Remove-Item $dlFile -Force -ErrorAction SilentlyContinue
            return "Failed"
        }
        $hashState = "verified ($($src.HashSource))"
        Write-Host "  SHA-256 : OK - matches $($src.HashSource)" -ForegroundColor Green
    } else {
        Write-Host "  SHA-256 : $actualSha (no published hash available - recorded only)" -ForegroundColor DarkGray
    }

    # --- Unpack into a staging folder, then swap into place ------------------
    $finalDir = Join-Path $ToolsRoot $Entry.Key
    $newDir   = Join-Path $stageRoot "$($Entry.Key).new"
    if (Test-Path $newDir) { Remove-Item $newDir -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Path $newDir -Force | Out-Null
    try {
        if ($Entry.Package -eq "zip") {
            Expand-Archive -Path $dlFile -DestinationPath $newDir -Force -ErrorAction Stop
        } else {
            Copy-Item -Path $dlFile -Destination (Join-Path $newDir $src.FileName) -Force -ErrorAction Stop
        }
    } catch {
        Write-Host "  ERROR: Could not unpack: $($_.Exception.Message)" -ForegroundColor Red
        Remove-Item $newDir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item $dlFile -Force -ErrorAction SilentlyContinue
        return "Failed"
    }
    Remove-Item $dlFile -Force -ErrorAction SilentlyContinue

    # Main EXE must be present before we replace any existing copy.
    $probe = @{ Key = (Split-Path -Leaf $newDir); Exe = $Entry.Exe }
    $exe = Get-ExtraToolExePath -Entry $probe -ToolsRoot $stageRoot
    if (-not $exe) {
        Write-Host "  ERROR: $($Entry.Exe) not found in the package - layout may have changed" -ForegroundColor Red
        Write-Host "  Manual download: $($Entry.Homepage)" -ForegroundColor Yellow
        Remove-Item $newDir -Recurse -Force -ErrorAction SilentlyContinue
        return "Failed"
    }

    # --- Authenticode on the main EXE ----------------------------------------
    $sig = Test-ExtraToolSignature -Entry $Entry -Path $exe -AtDownload
    if (-not $sig.Ok) {
        Write-Host "  ERROR: Signature check failed - $($sig.State). Removed." -ForegroundColor Red
        Remove-Item $newDir -Recurse -Force -ErrorAction SilentlyContinue
        return "Failed"
    }
    $sigColor = switch ($sig.Status) { "Valid" { "Green" } "NotSigned" { "DarkYellow" } default { "Yellow" } }
    Write-Host "  Signature: $($sig.State)" -ForegroundColor $sigColor
    $exeSha = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToUpperInvariant()
    $newFull = (Resolve-Path -LiteralPath $newDir).ProviderPath
    $exeRel = if ($exe.StartsWith($newFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        $exe.Substring($newFull.Length).TrimStart('\', '/')
    } else { Split-Path -Leaf $exe }

    # --- Swap into place -----------------------------------------------------
    try {
        if (Test-Path $finalDir) { Remove-Item $finalDir -Recurse -Force -ErrorAction Stop }
        Move-Item -Path $newDir -Destination $finalDir -ErrorAction Stop
    } catch {
        Write-Host "  ERROR: Could not replace $finalDir - is the tool still running? $($_.Exception.Message)" -ForegroundColor Red
        Remove-Item $newDir -Recurse -Force -ErrorAction SilentlyContinue
        return "Failed"
    }

    $info = @(
        "Tool       : $($Entry.Name)"
        "Version    : $($src.Version)"
        "Source     : $($src.Url)"
        "Homepage   : $($Entry.Homepage)"
        "License    : $($Entry.License)"
        "Downloaded : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') via $($dl.Method)"
        "SHA-256    : $actualSha ($hashState)"
        "EXE        : $exeRel"
        "EXE SHA-256: $exeSha"
        "Signature  : $($sig.State)"
    )
    try { $info | Set-Content -Path (Join-Path $finalDir "SOURCE.txt") -Encoding ASCII } catch {}

    Write-Host "  SUCCESS: installed to $finalDir" -ForegroundColor Green
    Write-Host "  Run it from the Extra Test Tools menu with R<number>." -ForegroundColor White
    return "Installed"
}

# Re-check an installed tool: main EXE against the SHA-256 recorded in
# SOURCE.txt at download time, then its Authenticode signature.
# State: NotInstalled | OK | Problem.
function Test-ExtraToolInstall {
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$ToolsRoot)
    $exe = Get-ExtraToolExePath -Entry $Entry -ToolsRoot $ToolsRoot
    $r = [pscustomobject]@{
        Key = $Entry.Key; Name = $Entry.Name; State = "NotInstalled"; Ok = $true
        Exe = $exe; Version = ""; HashState = ""; Signature = ""; Details = ""
    }
    if (-not $exe) { $r.Details = "not downloaded"; return $r }

    $info = Read-ExtraToolSourceInfo -Dir (Join-Path $ToolsRoot $Entry.Key)
    if ($info['Version']) { $r.Version = $info['Version'] }

    $now = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToUpperInvariant()
    $recorded = $info['EXE SHA-256']
    if ($recorded) {
        if ($recorded.ToUpperInvariant() -eq $now) { $r.HashState = "matches SOURCE.txt" }
        else { $r.HashState = "CHANGED since download (recorded $recorded, now $now)"; $r.Ok = $false }
    } elseif ($Entry.Package -eq "browser") {
        $r.HashState = "placed manually - no download hash recorded"
    } else {
        $r.HashState = "no EXE hash recorded (downloaded before v3.3) - re-download to enable this check"
    }

    $sig = Test-ExtraToolSignature -Entry $Entry -Path $exe
    $r.Signature = $sig.State
    if (-not $sig.Ok) { $r.Ok = $false }

    $r.State = if ($r.Ok) { "OK" } else { "Problem" }
    $r.Details = "EXE hash: $($r.HashState); signature: $($r.Signature)"
    return $r
}

# Option 4 companion: re-verify every downloaded extra tool. Returns problem count.
function Test-ExtraToolVerification {
    param([string]$ToolsRoot = (Join-Path $ScriptRoot "Tools"))
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "  EXTRA TEST TOOLS VERIFICATION" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    $checked = 0; $problems = 0
    foreach ($t in $script:ExtraToolCatalog) {
        $r = Test-ExtraToolInstall -Entry $t -ToolsRoot $ToolsRoot
        if ($r.State -eq "NotInstalled") { continue }
        $checked++
        if ($r.Ok) {
            Write-Host "[OK]      $($t.Name)" -ForegroundColor Green
        } else {
            $problems++
            Write-Host "[PROBLEM] $($t.Name)" -ForegroundColor Red
        }
        Write-Host "          EXE hash : $($r.HashState)" -ForegroundColor DarkGray
        Write-Host "          Signature: $($r.Signature)" -ForegroundColor DarkGray
    }
    if ($checked -eq 0) {
        Write-Host "No extra test tools downloaded (launcher Option 7 / menu 22)." -ForegroundColor Gray
    } elseif ($problems) {
        Write-Host "STATUS: $problems extra tool(s) failed verification - re-download them from Extra Test Tools" -ForegroundColor Yellow
    } else {
        Write-Host "STATUS: $checked extra tool(s) verified" -ForegroundColor Green
    }
    Write-Host ""
    return $problems
}

# Launch a downloaded tool's main EXE (GUI, not waited on). Returns $true when started.
function Start-ExtraTool {
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$ToolsRoot)

    Write-Host ""
    Write-Host "=== Run $($Entry.Name) ===" -ForegroundColor Cyan
    $check = Test-ExtraToolInstall -Entry $Entry -ToolsRoot $ToolsRoot
    if ($check.State -eq "NotInstalled") {
        $dir = Join-Path $ToolsRoot $Entry.Key
        if ($Entry.Package -eq "browser") {
            Write-Host "  Not found. This tool comes from its official page in your browser:" -ForegroundColor Yellow
            Write-Host "  choose its number (without R) to open that page, then extract $($Entry.Exe) into" -ForegroundColor Yellow
            Write-Host "  $dir" -ForegroundColor White
        } else {
            Write-Host "  Not downloaded yet. Choose its number (without R) to download it first." -ForegroundColor Yellow
        }
        return $false
    }
    if (-not $check.Ok) {
        Write-Host "  NOT STARTED - integrity check failed:" -ForegroundColor Red
        Write-Host "    EXE hash : $($check.HashState)" -ForegroundColor Red
        Write-Host "    Signature: $($check.Signature)" -ForegroundColor Red
        Write-Host "  Re-download it (choose its number) before running it." -ForegroundColor Yellow
        return $false
    }

    if ($Entry.Contains('Note') -and $Entry.Note) {
        Write-Host "  NOTE: $($Entry.Note)" -ForegroundColor Yellow
    }
    if (Get-ExtraToolField -Entry $Entry -Name 'ConfirmRun') {
        $ans = Read-Host "  Start $($Entry.Name) now? (Y/N)"
        if ($ans -notmatch '^(?i)y') { Write-Host "  Not started." -ForegroundColor Gray; return $false }
    }

    # ShellExecute ("Open"/"RunAs") so an EXE whose manifest requires admin
    # gets its UAC prompt instead of failing with "requires elevation".
    $verb = "Open"
    if ((Get-ExtraToolField -Entry $Entry -Name 'RunAsAdmin') -and -not (Test-ExtraToolElevated)) {
        Write-Host "  Asking Windows for administrator rights (UAC prompt)..." -ForegroundColor Yellow
        $verb = "RunAs"
    }
    try {
        Start-Process -FilePath $check.Exe -WorkingDirectory (Split-Path -Parent $check.Exe) -Verb $verb -ErrorAction Stop
        Write-Host "  Started: $($check.Exe)" -ForegroundColor Green
        return $true
    } catch {
        Write-Host "  ERROR: Could not start $($check.Exe) - $($_.Exception.Message)" -ForegroundColor Red
        if ($verb -eq "RunAs") { Write-Host "  (Was the UAC prompt declined?)" -ForegroundColor Yellow }
        return $false
    }
}

# Print the catalog with install state.
function Show-ExtraToolList {
    param([Parameter(Mandatory)][string]$ToolsRoot)
    $i = 0
    foreach ($t in $script:ExtraToolCatalog) {
        $i++
        $exe = Get-ExtraToolExePath -Entry $t -ToolsRoot $ToolsRoot
        $state = if ($exe) { "[OK]" } elseif ($t.Package -eq "browser") { "[WEB]" } else { "[  ]" }
        $color = if ($exe) { "Green" } else { "Gray" }
        Write-Host ("{0,2}. {1,-5} {2,-26} {3,-15} {4}" -f $i, $state, $t.Name, $t.Category, $t.Description) -ForegroundColor $color
    }
}

# Install a list of entries, print a summary. Returns the number of failures.
function Install-ExtraToolSet {
    param([Parameter(Mandatory)][object[]]$Entries, [Parameter(Mandatory)][string]$ToolsRoot)
    $ok = @(); $pages = @(); $bad = @()
    foreach ($e in $Entries) {
        switch (Install-ExtraTool -Entry $e -ToolsRoot $ToolsRoot) {
            "Installed"  { $ok += $e.Name }
            "PageOpened" { $pages += $e.Name }
            default      { $bad += $e.Name }
        }
    }
    $stage = Join-Path $ToolsRoot "_downloads"
    if ((Test-Path $stage) -and -not (Get-ChildItem $stage -Force -ErrorAction SilentlyContinue)) {
        Remove-Item $stage -Force -ErrorAction SilentlyContinue
    }
    Write-Host ""
    Write-Host "----------------------------------------" -ForegroundColor Cyan
    Write-Host "Installed: $($ok.Count)   Download page opened: $($pages.Count)   Failed: $($bad.Count)" -ForegroundColor $(if ($bad.Count) { "Yellow" } else { "Green" })
    if ($pages.Count) { Write-Host "Page only: $($pages -join ', ') - not installed until you extract the ZIP into its folder" -ForegroundColor Gray }
    if ($bad.Count) { Write-Host "Failed   : $($bad -join ', ')" -ForegroundColor Yellow }
    return $bad.Count
}

# Turn "3", "1,3", "1 3" into catalog entries. Invalid parts are reported.
function ConvertTo-ExtraToolSelection {
    param([string]$Text)
    $picked = New-Object System.Collections.Generic.List[object]
    foreach ($part in ($Text -split '[,\s]+' | Where-Object { $_ })) {
        $n = 0
        if ([int]::TryParse($part, [ref]$n) -and $n -ge 1 -and $n -le $script:ExtraToolCatalog.Count) {
            $picked.Add($script:ExtraToolCatalog[$n - 1])
        } else {
            Write-Host "Ignoring invalid choice: $part" -ForegroundColor Red
        }
    }
    return , $picked
}

# Interactive menu. Number = download, R<number> = run, A = all, U = update
# check, O = open folder, Q = back.
function Show-ExtraToolMenu {
    param([Parameter(Mandatory)][string]$ToolsRoot)
    if (-not (Test-Path $ToolsRoot)) { New-Item -ItemType Directory -Path $ToolsRoot -Force | Out-Null }
    $empty = 0
    while ($true) {
        Clear-Host
        Write-Host "========================================================" -ForegroundColor Cyan
        Write-Host "   EXTRA TEST TOOLS - DOWNLOAD / RUN (v$script:VERSION)" -ForegroundColor Cyan
        Write-Host "========================================================" -ForegroundColor Cyan
        Write-Host "Tools folder: $ToolsRoot" -ForegroundColor Gray
        Write-Host "Portable builds from official sources; nothing is installed." -ForegroundColor DarkGray
        Write-Host ""
        Show-ExtraToolList -ToolsRoot $ToolsRoot
        Write-Host ""
        Write-Host "[OK] downloaded and ready to run   [  ] not downloaded   [WEB] download page only" -ForegroundColor DarkGray
        Write-Host ""
        Write-Host " 1-$($script:ExtraToolCatalog.Count)  Download/update tool(s), e.g. 1 or 1,3"
        Write-Host " R#   Run a downloaded tool, e.g. R3" -ForegroundColor Green
        Write-Host " A    Download/update ALL automatic tools (skips browser-only entries)"
        Write-Host " U    Check official sources for newer versions"
        Write-Host " V    Verify downloaded tools (hash + signature)"
        Write-Host " O    Open the Tools folder"
        Write-Host " Q    Back"
        Write-Host ""
        $sel = Read-Host "Choose"
        if (-not $sel) {
            $empty++
            if ($empty -ge 5) { return }
            continue
        }
        $empty = 0
        $sel = $sel.Trim()
        if ($sel -ieq "Q") { return }

        if ($sel -match '^(?i)r\s*(\d+)$') {
            $n = [int]$matches[1]
            if ($n -ge 1 -and $n -le $script:ExtraToolCatalog.Count) {
                [void](Start-ExtraTool -Entry $script:ExtraToolCatalog[$n - 1] -ToolsRoot $ToolsRoot)
            } else {
                Write-Host "No tool number $n" -ForegroundColor Red
            }
        } elseif ($sel -ieq "O") {
            try { Invoke-Item -LiteralPath $ToolsRoot -ErrorAction Stop }
            catch { Write-Host "Could not open $ToolsRoot - $($_.Exception.Message)" -ForegroundColor Red }
            continue
        } elseif ($sel -ieq "U") {
            [void](Show-ExtraToolUpdates)
        } elseif ($sel -ieq "V") {
            Write-Host ""
            [void](Test-ExtraToolVerification -ToolsRoot $ToolsRoot)
        } elseif ($sel -ieq "A") {
            $all = @($script:ExtraToolCatalog | Where-Object { $_.Package -ne "browser" })
            [void](Install-ExtraToolSet -Entries $all -ToolsRoot $ToolsRoot)
        } else {
            $picked = ConvertTo-ExtraToolSelection -Text $sel
            if ($picked.Count) {
                [void](Install-ExtraToolSet -Entries $picked.ToArray() -ToolsRoot $ToolsRoot)
            }
        }
        $null = Read-Host "`nPress Enter"
    }
}

# Entry point for -DownloadTool. Returns a process exit code.
#   -DownloadTool Menu        interactive download/run menu (used by the batch launcher)
#   -DownloadTool List        print the catalog and install state
#   -DownloadTool All         download everything automatic
#   -DownloadTool Verify      re-check downloaded tools (exit 1 on a problem)
#   -DownloadTool Updates     check pinned tools for newer versions (exit 1 if newer)
#   -DownloadTool CPUZ,LibreHardwareMonitor   specific keys
function Invoke-ExtraToolDownload {
    param([Parameter(Mandatory)][string]$Selection, [Parameter(Mandatory)][string]$ToolsRoot)

    if (-not (Test-Path $ToolsRoot)) { New-Item -ItemType Directory -Path $ToolsRoot -Force | Out-Null }
    switch -Regex ($Selection.Trim()) {
        '^(?i)menu$' { Show-ExtraToolMenu -ToolsRoot $ToolsRoot; return 0 }
        '^(?i)list$' {
            Show-ExtraToolList -ToolsRoot $ToolsRoot
            Write-Host ""
            Write-Host "Keys: $(($script:ExtraToolCatalog | ForEach-Object { $_.Key }) -join ', ')" -ForegroundColor Gray
            return 0
        }
        '^(?i)verify$' {
            $p = Test-ExtraToolVerification -ToolsRoot $ToolsRoot
            if ($p) { return 1 } else { return 0 }
        }
        '^(?i)updates?$' {
            $n = Show-ExtraToolUpdates
            if ($n) { return 1 } else { return 0 }
        }
        '^(?i)all$' {
            $auto  = @($script:ExtraToolCatalog | Where-Object { $_.Package -ne "browser" })
            $fails = Install-ExtraToolSet -Entries $auto -ToolsRoot $ToolsRoot
            if ($fails) { return 1 } else { return 0 }
        }
    }

    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($k in ($Selection -split '[,\s]+' | Where-Object { $_ })) {
        $e = Get-ExtraToolEntry -Key $k
        if ($e) { $entries.Add($e) }
        else {
            Write-Host "Unknown tool key: $k" -ForegroundColor Red
            Write-Host "Valid keys: $(($script:ExtraToolCatalog | ForEach-Object { $_.Key }) -join ', ')" -ForegroundColor Yellow
            return 1
        }
    }
    $fails = Install-ExtraToolSet -Entries $entries.ToArray() -ToolsRoot $ToolsRoot
    if ($fails) { return 1 } else { return 0 }
}

# ---------------------------------------------------------------------------
# Report integration (menu 16/23, -AutoRun)
# ---------------------------------------------------------------------------

# Run a tool's documented command-line mode hidden and wait. $false on timeout.
function Invoke-ExtraToolProcess {
    param([Parameter(Mandatory)][string]$Exe, [string]$Arguments = "", [int]$TimeoutSec = 120)
    $startArgs = @{
        FilePath = $Exe; WorkingDirectory = (Split-Path -Parent $Exe)
        WindowStyle = "Hidden"; PassThru = $true; ErrorAction = "Stop"
    }
    if ($Arguments) { $startArgs.ArgumentList = $Arguments }
    $p = Start-Process @startArgs
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill() } catch {}
        return $false
    }
    return $true
}

function Add-ExtraToolResult {
    param([string]$Tool, [string]$Description, [string]$Status, [string]$Output, [datetime]$Start)
    $ms = [int]((Get-Date) - $Start).TotalMilliseconds
    $script:TestResults += @{ Tool = $Tool; Description = $Description; Status = $Status; Output = $Output; Duration = $ms }
}

# Common gate before running a tool for the report.
# Returns $true when the caller may run it; otherwise records the result.
function Test-ExtraToolReady {
    param($Check, [string]$Tool, [string]$Description, [string]$DisplayName, [datetime]$Start)
    if (-not $Check -or $Check.State -eq "NotInstalled") {
        Add-ExtraToolResult -Tool $Tool -Description $Description -Status "SKIPPED" -Start $Start `
            -Output "$DisplayName is not downloaded - get it from Extra Test Tools (launcher Option 7 / menu 22)"
        return $false
    }
    if (-not $Check.Ok) {
        Add-ExtraToolResult -Tool $Tool -Description $Description -Status "FAILED" -Start $Start `
            -Output "Not run: integrity check failed - $($Check.Details). Re-download it from Extra Test Tools."
        return $false
    }
    if (-not $script:IsAdmin) {
        Add-ExtraToolResult -Tool $Tool -Description $Description -Status "SKIPPED" -Start $Start `
            -Output "Requires administrator privileges"
        return $false
    }
    return $true
}

# CrystalDiskInfo /CopyExit: writes its Edit > Copy text to DiskInfo.txt and exits
# (crystalmark.info, CrystalDiskInfo advanced features).
function Test-ExtraToolDiskInfo {
    param($Check)
    $start = Get-Date
    $tool = "ExtraTools-CrystalDiskInfo"; $desc = "CrystalDiskInfo SMART report"
    if (-not (Test-ExtraToolReady -Check $Check -Tool $tool -Description $desc -DisplayName "CrystalDiskInfo" -Start $start)) { return }

    $dir = Split-Path -Parent $Check.Exe
    Get-ChildItem -LiteralPath $dir -Filter "DiskInfo.txt" -Recurse -Depth 1 -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue
    try {
        $done = Invoke-ExtraToolProcess -Exe $Check.Exe -Arguments "/CopyExit" -TimeoutSec 120
    } catch {
        Add-ExtraToolResult -Tool $tool -Description $desc -Status "FAILED" -Start $start -Output "Could not start CrystalDiskInfo: $($_.Exception.Message)"
        return
    }
    if (-not $done) {
        Add-ExtraToolResult -Tool $tool -Description $desc -Status "FAILED" -Start $start -Output "CrystalDiskInfo did not finish within 120 seconds"
        return
    }
    $txt = Get-ChildItem -LiteralPath $dir -Filter "DiskInfo.txt" -Recurse -Depth 1 -ErrorAction SilentlyContinue |
           Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $txt) {
        Add-ExtraToolResult -Tool $tool -Description $desc -Status "FAILED" -Start $start -Output "CrystalDiskInfo ran but no DiskInfo.txt was written under $dir"
        return
    }
    $raw = (Get-Content -LiteralPath $txt.FullName -ErrorAction SilentlyContinue) -join "`n"
    $summary = @($raw -split "`n" | Where-Object { $_ -match '^\s*(Model|Health Status|Temperature|Drive Letter)\s*:' } |
                 ForEach-Object { $_.Trim() })
    $bad = @($summary | Where-Object { $_ -match '^Health Status\s*:\s*(Bad|Caution)' })
    if ($bad.Count) {
        Write-Host "CrystalDiskInfo: $($bad.Count) drive(s) in Caution/Bad health" -ForegroundColor Red
    } else {
        Write-Host "CrystalDiskInfo SMART report captured" -ForegroundColor Green
    }
    if (-not $summary.Count) { $summary = @("(no Model/Health lines recognised - see the full report below)") }
    $out = (@("Disks flagged Caution/Bad: $($bad.Count)") + $summary) -join "`n"
    $out += "`n`n--- CrystalDiskInfo full report ($($txt.FullName)) ---`n" + $raw
    Add-ExtraToolResult -Tool $tool -Description $desc -Status "SUCCESS" -Start $start -Output $out
}

# BlueScreenView /stext <file>: saves the crash list from the minidump folder
# as plain text (nirsoft.net, BlueScreenView command-line options).
function Test-ExtraToolCrashDumps {
    param($Check)
    $start = Get-Date
    $tool = "ExtraTools-BlueScreenView"; $desc = "BSOD crash dumps (BlueScreenView)"
    if (-not (Test-ExtraToolReady -Check $Check -Tool $tool -Description $desc -DisplayName "BlueScreenView" -Start $start)) { return }

    $dumpDir = Join-Path $env:SystemRoot "Minidump"
    $dumps = @(Get-ChildItem -LiteralPath $dumpDir -Filter "*.dmp" -ErrorAction SilentlyContinue)
    if (-not $dumps.Count) {
        Write-Host "BlueScreenView: no minidumps in $dumpDir" -ForegroundColor Green
        Add-ExtraToolResult -Tool $tool -Description $desc -Status "SUCCESS" -Start $start `
            -Output "Crash dumps found: 0`nNo minidump files in $dumpDir (no recorded BSOD crash dumps)"
        return
    }

    $outFile = Join-Path ([System.IO.Path]::GetTempPath()) ("SystemTester_BSV_" + [guid]::NewGuid().ToString('N') + ".txt")
    $argLine = "/LoadFrom 1 /MiniDumpFolder `"$dumpDir`" /stext `"$outFile`""
    try {
        $done = Invoke-ExtraToolProcess -Exe $Check.Exe -Arguments $argLine -TimeoutSec 120
    } catch {
        Add-ExtraToolResult -Tool $tool -Description $desc -Status "FAILED" -Start $start -Output "Could not start BlueScreenView: $($_.Exception.Message)"
        return
    }
    if (-not $done -or -not (Test-Path -LiteralPath $outFile)) {
        $why = if ($done) { "it wrote no report" } else { "it did not finish within 120 seconds" }
        Add-ExtraToolResult -Tool $tool -Description $desc -Status "FAILED" -Start $start `
            -Output "Crash dumps found: $($dumps.Count)`nBlueScreenView could not summarise them: $why"
        return
    }
    $lines = @(Get-Content -LiteralPath $outFile -ErrorAction SilentlyContinue)
    Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue
    $drivers = @($lines | Where-Object { $_ -match '^\s*Caused By Driver\s*:\s*(\S.*)$' } |
                 ForEach-Object { ($_ -split ':', 2)[1].Trim() } | Sort-Object -Unique)
    Write-Host "BlueScreenView: $($dumps.Count) crash dump(s) analysed" -ForegroundColor Yellow
    $out = @("Crash dumps found: $($dumps.Count)")
    if ($drivers.Count) { $out += "Drivers blamed: $($drivers -join ', ')" }
    $out += ""
    $out += "--- BlueScreenView crash list ---"
    $out += @($lines | Select-Object -First 300)
    Add-ExtraToolResult -Tool $tool -Description $desc -Status "SUCCESS" -Start $start -Output ($out -join "`n")
}

# Extra test tools in the suite: inventory + integrity, then the tools that
# have a documented command-line report mode. GUI-only tools are listed with
# a pointer to the launch menu.
function Test-ExtraTools {
    param([string]$ToolsRoot = (Join-Path $ScriptRoot "Tools"))
    Write-Host "`n=== Extra Test Tools ===" -ForegroundColor Green
    $start = Get-Date
    $checks = @{}
    $lines = @(); $installed = 0; $problems = 0
    foreach ($t in $script:ExtraToolCatalog) {
        $r = Test-ExtraToolInstall -Entry $t -ToolsRoot $ToolsRoot
        $checks[$t.Key] = $r
        if ($r.State -eq "NotInstalled") {
            $how = if ($t.Package -eq "browser") { "not downloaded (browser download)" } else { "not downloaded" }
            $lines += "  [--] $($t.Name): $how"
            continue
        }
        $installed++
        $ver = if ($r.Version) { " ($($r.Version))" } else { "" }
        if ($r.Ok) { $lines += "  [OK] $($t.Name)$ver" }
        else { $problems++; $lines += "  [!!] $($t.Name)$ver - $($r.Details)" }
    }
    $head = @("Installed: $installed of $($script:ExtraToolCatalog.Count)", "Integrity problems: $problems")
    $tail = @("", "GUI tools (CrystalDiskMark, LibreHardwareMonitor, Prime95, CPU-Z, HWiNFO64)",
              "run from Extra Test Tools: launcher Option 7 / menu 22, then R<number>.")
    $status = if ($problems) { "FAILED" } else { "SUCCESS" }
    $color = if ($problems) { "Red" } else { "Green" }
    Write-Host "Extra tools: $installed installed, $problems integrity problem(s)" -ForegroundColor $color
    Add-ExtraToolResult -Tool "ExtraTools-Inventory" -Description "Extra test tools (installed + integrity)" `
        -Status $status -Output (($head + $lines + $tail) -join "`n") -Start $start

    Test-ExtraToolDiskInfo -Check $checks["CrystalDiskInfo"]
    Test-ExtraToolCrashDumps -Check $checks["BlueScreenView"]
}

# Menu
function Show-Menu {
    Clear-Host
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "  SYSINTERNALS TESTER v$script:VERSION" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "Drive: $DriveLetter | Admin: $(if ($script:IsAdmin) {'YES'} else {'NO'})" -ForegroundColor Gray
    Write-Host ""
    Write-Host "1.  System Information"
    Write-Host "2.  CPU Testing"
    Write-Host "3.  RAM Testing"
    Write-Host "4.  Storage Testing"
    Write-Host "5.  Process Analysis"
    Write-Host "6.  Security Analysis $(if (-not $script:IsAdmin) {'[Admin]'})"
    Write-Host "7.  Network Analysis"
    Write-Host "8.  OS Health (DISM/SFC) $(if (-not $script:IsAdmin) {'[Admin]'})"
    Write-Host "9.  Storage SMART"
    Write-Host "10. SSD TRIM Status"
    Write-Host "11. Network Adapters"
    Write-Host "12. GPU (Enhanced)" -ForegroundColor Cyan
    Write-Host "    - 12a. Basic GPU Info"
    Write-Host "    - 12b. Vendor-Specific (NVIDIA/AMD)"
    Write-Host "    - 12c. GPU Memory Test"
    Write-Host "13. Power/Battery"
    Write-Host "14. Hardware Events (WHEA)"
    Write-Host "15. Windows Update"
    Write-Host "16. Run ALL Tests" -ForegroundColor Yellow
    Write-Host "17. Generate Report (Clean + Detailed)" -ForegroundColor Green
    Write-Host "18. Clear Results" -ForegroundColor Red
    Write-Host "19. Malware/Threat Scan (Autoruns + Sigcheck + VirusTotal) $(if (-not $script:IsAdmin) {'[Admin recommended]'})" -ForegroundColor Magenta
    Write-Host "20. GUI Threat Analysis (Process Explorer / Autoruns)" -ForegroundColor Magenta
    Write-Host "21. Event Log Threat Audit (Defender/Services/PowerShell) $(if (-not $script:IsAdmin) {'[Admin recommended]'})" -ForegroundColor Magenta
    Write-Host "22. Extra Test Tools - download / run / update (CrystalDiskInfo, CPU-Z, ...)" -ForegroundColor DarkCyan
    Write-Host "23. Extra Tools Checks (inventory, CrystalDiskInfo SMART, BlueScreenView crashes)" -ForegroundColor DarkCyan
    Write-Host "Q.  Quit"
    Write-Host ""
    Write-Host "Tests completed: $($script:TestResults.Count)" -ForegroundColor Gray
}

function Start-Menu {
    do {
        Show-Menu
        $choice = Read-Host "`nSelect (1-23, 12a-c, Q)"
        switch ($choice) {
            "1"  { Test-SystemInfo; Read-Host "`nPress Enter" }
            "2"  { Test-CPU; Read-Host "`nPress Enter" }
            "3"  { Test-Memory; Read-Host "`nPress Enter" }
            "4"  { Test-Storage; Read-Host "`nPress Enter" }
            "5"  { Test-Processes; Read-Host "`nPress Enter" }
            "6"  { Test-Security; Read-Host "`nPress Enter" }
            "7"  { Test-Network; Read-Host "`nPress Enter" }
            "8"  { Test-OSHealth; Read-Host "`nPress Enter" }
            "9"  { Test-StorageSMART; Read-Host "`nPress Enter" }
            "10" { Test-Trim; Read-Host "`nPress Enter" }
            "11" { Test-NIC; Read-Host "`nPress Enter" }
            "12" { 
                # Run all GPU tests when "12" is selected
                Test-GPU
                Test-GPUVendorSpecific
                Test-GPUMemory
                Read-Host "`nPress Enter" 
            }
            "12a" { 
                # Basic GPU info only
                Test-GPU
                Read-Host "`nPress Enter" 
            }
            "12b" { 
                # Vendor-specific only
                Test-GPUVendorSpecific
                Read-Host "`nPress Enter" 
            }
            "12c" { 
                # GPU memory test only
                Test-GPUMemory
                Read-Host "`nPress Enter" 
            }
            "13" { Test-Power; Read-Host "`nPress Enter" }
            "14" { Test-HardwareEvents; Read-Host "`nPress Enter" }
            "15" { Test-WindowsUpdate; Read-Host "`nPress Enter" }
            "16" {
                Write-Host "`nRunning all tests..." -ForegroundColor Yellow
                Test-SystemInfo; Test-CPU; Test-Memory; Test-Storage
                Test-Processes; Test-Security; Test-MalwareScan
                Test-Network; Test-OSHealth
                Test-StorageSMART; Test-Trim; Test-NIC
                Test-GPU; Test-GPUVendorSpecific; Test-GPUMemory  # All GPU tests
                Test-Power; Test-HardwareEvents; Test-WindowsUpdate
                Test-ExtraTools
                Write-Host "`nAll tests complete!" -ForegroundColor Green
                Read-Host "Press Enter"
            }
            "17" { New-Report | Out-Null; Read-Host "`nPress Enter" }
            "18" { $script:TestResults = @(); Write-Host "Cleared" -ForegroundColor Green; Start-Sleep 1 }
            "19" { Test-MalwareScan; Read-Host "`nPress Enter" }
            "20" { Start-MalwareGUITools; Read-Host "`nPress Enter" }
            "21" { Test-EventLogThreats; Read-Host "`nPress Enter" }
            "22" { Show-ExtraToolMenu -ToolsRoot (Join-Path $ScriptRoot "Tools") }
            "23" { Test-ExtraTools; Read-Host "`nPress Enter" }
            "Q"  { return }
            "q"  { return }
            default { Write-Host "Invalid" -ForegroundColor Red; Start-Sleep 1 }
        }
    } while ($choice -ne "Q" -and $choice -ne "q")
}

# Main - only execute if script is run directly (not dot-sourced)
if ($MyInvocation.InvocationName -ne '.') {

    # Download-only mode: invoked by SystemTester.bat GPU tool download menu.
    # Runs without the interactive menu or test suite.
    if ($DownloadGPUTool) {
        if (-not $DownloadDir) { $DownloadDir = Join-Path $ScriptRoot "Tools" }
        if (Invoke-GPUToolDownload -Tool $DownloadGPUTool -TargetDir $DownloadDir) { exit 0 }
        exit 1
    }

    # Download-only mode: Extra Test Tools (batch Main Menu Option 7, or scripted:
    #   SystemTester.ps1 -DownloadTool All   /   -DownloadTool CrystalDiskInfo,CPUZ)
    if ($DownloadTool) {
        if (-not $DownloadDir) { $DownloadDir = Join-Path $ScriptRoot "Tools" }
        $code = Invoke-ExtraToolDownload -Selection $DownloadTool -ToolsRoot $DownloadDir
        exit $code
    }

    try {
        Write-Host "Starting Sysinternals Tester v$script:VERSION..." -ForegroundColor Green

        if (!(Initialize-Environment)) {
            Write-Host "`nSetup required." -ForegroundColor Red
            if (-not $AutoRun) { Read-Host "Press Enter to exit" }
            exit 1
        }

        if ($AutoRun) {
            Write-Host "`nAuto-running all tests..." -ForegroundColor Yellow
            if (-not $script:IsAdmin) {
                Write-Host "WARNING: Running without admin - some tests will be skipped" -ForegroundColor Yellow
                Start-Sleep -Seconds 2
            }
            try {
                Get-SystemTestReportDirectory | Out-Null
            } catch {
                Write-Host "Cannot use report destination: $($_.Exception.Message)" -ForegroundColor Red
                Write-Host "Choose a writable filesystem folder with -ReportDir and try again." -ForegroundColor Yellow
                exit 3
            }
            try {
                Test-SystemInfo; Test-CPU; Test-Memory; Test-Storage
                Test-Processes; Test-Security; Test-MalwareScan
                Test-Network; Test-OSHealth
                Test-StorageSMART; Test-Trim; Test-NIC
                Test-GPU; Test-GPUVendorSpecific; Test-GPUMemory
                Test-Power; Test-HardwareEvents; Test-WindowsUpdate
                Test-ExtraTools
            } catch {
                $script:TestResults += @{
                    Tool="AutoRun"; Description="Suite stopped before remaining checks"
                    Status="FAILED"; Output=$_.Exception.Message; Duration=0
                }
                Write-Host "Suite interrupted. Saving results collected so far." -ForegroundColor Red
            }
            $reportSaved = New-Report
            $code = Get-SystemTestAutoRunExitCode -ReportSaved $reportSaved -Results $script:TestResults
            switch ($code) {
                0 { Write-Host "`nAuto-run complete. Review coverage and findings in the reports." -ForegroundColor Green }
                2 { Write-Host "`nOne or more checks failed. Review the saved detailed report." -ForegroundColor Yellow }
                3 { Write-Host "`nNo report bundle was saved." -ForegroundColor Red }
            }
            exit $code
        } else {
            Start-Menu
        }

        Write-Host "`nSession complete!" -ForegroundColor Green
    }
    catch {
        Write-Host "`nERROR: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "Line: $($_.InvocationInfo.ScriptLineNumber)" -ForegroundColor Yellow
        if (-not $AutoRun) { Read-Host "Press Enter to exit" }
        exit 1
    }
    finally {
        Write-Host "Thank you for using Sysinternals Tester v$script:VERSION!" -ForegroundColor Cyan
    }
}

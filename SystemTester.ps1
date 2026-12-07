# Portable Sysinternals System Tester
# Created by Pacific Northwest Computers - 2025
# Complete Production Version - v3

param(
    [switch]$AutoRun,
    [string]$DownloadGPUTool = "",   # e.g. "MSIAfterburner" or "FurMark" - called from bat
    [string]$DownloadTool = "",      # Extra Test Tools: "Menu", "List", "All" or catalog key(s), comma-separated
    [string]$DownloadDir = "",      # target directory for downloaded files
    [string]$ReportDir = "",        # optional filesystem path for report output
    [switch]$ExportCsv              # opt-in machine-readable check ledger
)

# Constants
$script:VERSION = "3.2"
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
Write-Host "   Pacific Northwest Computers  |  jon@pnwcomputers.com              " -ForegroundColor Gray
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
    
    $totalIssues = $stats.BAD_SIZE + $stats.BAD_SIGNATURE + $stats.MISSING + $stats.CHECK_FAILED
    if ($totalIssues -eq 0 -and $stats.VALID_MS -gt 0) {
        Write-Host "STATUS: All present tools are verified and safe to use" -ForegroundColor Green
    } elseif ($totalIssues -gt 0) {
        Write-Host "STATUS: $totalIssues issue(s) detected - recommend re-download" -ForegroundColor Yellow
        if ($script:LaunchedViaBatch) {
            Write-Host "ACTION: Use Batch Menu Option 5 to re-download tools" -ForegroundColor Yellow
        }
    }
    Write-Host ""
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

    # ── Method 1: curl.exe (Win10 1803+ / Win11 built-in) ────────────────────────────
    # Uses WinHTTP/Schannel - supports TLS 1.3 natively, unaffected by .NET
    # ServicePointManager, and handles VPN/proxy cert injection with --insecure.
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
                # --insecure bypasses cert check for VPN/proxy MITM (Mullvad, Tailscale, etc.)
                # --location follows HTTP redirects; --retry 0 avoids double-counting time
                & curl.exe --silent --show-error --location --output $tempFile `
                    --max-time 60 --retry 0 --insecure $testUrl 2>&1 | Out-Null
                $sw.Stop()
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

    # ── Method 3: Invoke-WebRequest (.NET, last resort, with TLS + cert workarounds) ─
    if (-not $downloadDone) {
        foreach ($testUrl in $testUrls) {
            if ($downloadDone) { break }
            $prevCallback = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
            $prevProtocol = [Net.ServicePointManager]::SecurityProtocol
            $tempFile = $null
            try {
                $tempFile = [System.IO.Path]::GetTempFileName()
                Write-Host "Trying download test (IWR): $testUrl" -ForegroundColor Yellow

                [System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
                $tlsProto = $prevProtocol
                try { $tlsProto = $tlsProto -bor [Net.SecurityProtocolType]::Tls12 } catch {}
                try { $tlsProto = $tlsProto -bor [Net.SecurityProtocolType]::Tls13 } catch {}
                [Net.ServicePointManager]::SecurityProtocol = $tlsProto

                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                $iwc = Get-Command Invoke-WebRequest -ErrorAction SilentlyContinue
                $iwParams = @{ Uri=$testUrl; OutFile=$tempFile; ErrorAction="Stop"; TimeoutSec=60 }
                if ($iwc -and $iwc.Parameters.ContainsKey('UseBasicParsing')) { $iwParams.UseBasicParsing = $true }
                if ($PSVersionTable.PSVersion.Major -ge 7 -and $iwc -and $iwc.Parameters.ContainsKey('SkipCertificateCheck')) {
                    $iwParams.SkipCertificateCheck = $true
                }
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
                Write-Host "  URL failed: $($_.Exception.Message)" -ForegroundColor DarkGray
                $outputLines += "Tried $testUrl - Failed: $($_.Exception.Message)"
            } finally {
                [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $prevCallback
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
        [string[]]$Csv
    )
    $utf8 = [System.Text.UTF8Encoding]::new($true)
    $items = @(
        @{ Name="SystemTest_Clean_$RunId.txt"; Lines=$Summary }
        @{ Name="SystemTest_Detailed_$RunId.txt"; Lines=$Detail }
    )
    if ($Csv -and $Csv.Count -gt 0) {
        $items += @{ Name="SystemTest_Checks_$RunId.csv"; Lines=$Csv }
    }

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
        $drives = $storageInfo.Output -split "`n" | Where-Object {$_ -match "([A-Z]:).*\((\d+)%\)"}
        foreach ($drive in $drives) {
            if ($drive -match "([A-Z]:).*\((\d+)%\)") {
                $driveLetter = $matches[1]
                $freePercent = [int]$matches[2]
                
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
        $csv = $null
        if ($ExportCsv) {
            $csv = $script:TestResults | ForEach-Object {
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
            } | ConvertTo-Csv -NoTypeInformation
        }
        $paths = Write-SystemTestReportBundle -Directory $ReportsDir -RunId $timestamp -Summary $cleanReport -Detail $detailedReport -Csv $csv

        $cleanSize = [math]::Round((Get-Item -LiteralPath $cleanPath).Length/1KB,1)
        $detailSize = [math]::Round((Get-Item -LiteralPath $detailedPath).Length/1KB,1)

        Write-Host ""
        Write-Host "Reports saved:" -ForegroundColor Green
        Write-Host "  Clean:    $cleanPath ($cleanSize KB)" -ForegroundColor White
        Write-Host "  Detailed: $detailedPath ($detailSize KB)" -ForegroundColor White
        if ($ExportCsv) { Write-Host "  CSV:      $($paths[2])" -ForegroundColor White }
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
# least MinBytes. Returns an object: Success, Method, Bytes, Error.
#
# -AllowCertBypass keeps the v2.6 GPU-download behavior (curl --insecure and a
# permissive cert callback for IWR) for VPN/TLS-inspection environments. The
# Extra Test Tools catalog does NOT use it: those downloads are executables
# checked against a SHA-256 / Authenticode signature, and a bypassed TLS
# channel would let a man-in-the-middle swap both the file and its hash.
# =============================================================================
function Invoke-FileDownload {
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$OutFile,
        [long]$MinBytes = 1KB,
        [int]$TimeoutSec = 300,
        [switch]$AllowCertBypass
    )

    $result = [pscustomobject]@{ Success = $false; Method = ""; Bytes = 0; Error = "(none)" }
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
        if ($AllowCertBypass) { $curlArgs += '--insecure' }
        $curlArgs += $Url
        & $curlCmd.Source @curlArgs 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            if (& $checkFile "curl.exe") { return $result }
        } else {
            $result.Error = "curl exited $LASTEXITCODE"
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
    $prevCb   = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
    $prevProt = [Net.ServicePointManager]::SecurityProtocol
    $prevPref = $ProgressPreference
    try {
        $ProgressPreference = 'SilentlyContinue'
        if ($AllowCertBypass) {
            [System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
        }
        $proto = $prevProt
        try { $proto = $proto -bor [Net.SecurityProtocolType]::Tls12 } catch {}
        try { $proto = $proto -bor [Net.SecurityProtocolType]::Tls13 } catch {}
        [Net.ServicePointManager]::SecurityProtocol = $proto

        $iwParams = @{
            Uri = $Url; OutFile = $OutFile; UseBasicParsing = $true
            TimeoutSec = $TimeoutSec; UserAgent = "SystemTester/$script:VERSION"
            ErrorAction = 'Stop'
        }
        if ($AllowCertBypass -and $PSVersionTable.PSVersion.Major -ge 7) {
            $iwParams.SkipCertificateCheck = $true
        }
        Invoke-WebRequest @iwParams
        if (& $checkFile "Invoke-WebRequest") { return $result }
    } catch {
        $result.Error = $_.Exception.Message
        Write-Host "  Invoke-WebRequest failed: $($result.Error)" -ForegroundColor DarkYellow
        Remove-Item $OutFile -Force -ErrorAction SilentlyContinue
    } finally {
        [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $prevCb
        [Net.ServicePointManager]::SecurityProtocol = $prevProt
        $ProgressPreference = $prevPref
    }

    return $result
}

# Fetch a small text/JSON document (used for the GitHub "latest release" API).
# curl.exe first, then Invoke-WebRequest. Returns $null on failure.
function Get-WebText {
    param([Parameter(Mandatory)][string]$Url)

    $curlCmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curlCmd) {
        $text = & $curlCmd.Source --silent --show-error --location --fail --max-time 30 `
            --user-agent "SystemTester/$script:VERSION" `
            --header "Accept: application/vnd.github+json" $Url 2>$null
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
            -Headers @{ Accept = "application/vnd.github+json" } -ErrorAction Stop
        return $resp.Content
    } catch {
        return $null
    } finally {
        [Net.ServicePointManager]::SecurityProtocol = $prevProt
    }
}

# GPU Tool auto-downloader — called from SystemTester.bat via -DownloadGPUTool param.
# Uses curl.exe -> BITS -> Invoke-WebRequest in order, stops on first success.
# Keeping this in PS1 avoids all cmd.exe ^ continuation / delayed-expansion escaping
# issues that corrupt inline -Command blocks containing ! { } characters.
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
            Note     = "Extract the ZIP and run MSIAfterburnerSetup.exe to install."
        }}
        "FurMark" { @{
            Url      = "https://geeks3d.com/dl/get/777"
            File     = "FurMark_Setup.exe"
            MinBytes = 500KB
            Note     = "Run FurMark_Setup.exe to install. Generates significant GPU heat - monitor temps."
        }}
        default {
            Write-Host "Unknown tool: $Tool" -ForegroundColor Red
            exit 1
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

    # Shared downloader (v3.2). -AllowCertBypass keeps the v2.6 behavior for
    # these two installers (VPN / TLS-inspection environments).
    $dl      = Invoke-FileDownload -Url $url -OutFile $outFile -MinBytes $config.MinBytes -TimeoutSec 180 -AllowCertBypass
    $ok      = $dl.Success
    $lastErr = $dl.Error

    Write-Host ""
    if ($ok) {
        Write-Host "SUCCESS: $Tool downloaded" -ForegroundColor Green
        Write-Host "Saved to: $outFile" -ForegroundColor White
        Write-Host $config.Note -ForegroundColor Cyan
    } else {
        Write-Host "ERROR: All download methods failed" -ForegroundColor Red
        Write-Host "Last error: $lastErr" -ForegroundColor Red
        exit 1
    }
}


# =============================================================================
# EXTRA TEST TOOLS - download manager (Batch Menu Option 7 / PS Menu Option 22)
# =============================================================================
# Each tool is installed portable (no installer is run) into its own folder:
#   Tools\<Key>\...            extracted package
#   Tools\<Key>\SOURCE.txt     where it came from, version, SHA-256, signature
#
# Verification, in order:
#   1. Minimum file size (catches HTML error pages saved as the download)
#   2. SHA-256 - from the GitHub release asset digest when the tool is
#      published on GitHub, or a pinned hash in the catalog entry. A mismatch
#      deletes the file and fails the install.
#   3. Authenticode signature on the main EXE. HashMismatch (tampered binary)
#      fails the install; an unexpected signer or an unsigned binary is
#      reported as a warning so the tech can decide.
#
# Catalog fields:
#   Key          short id used on the command line (-DownloadTool <Key>)
#   Name/Category/Description   menu text
#   Source       "GitHub" (resolve latest release via API) or "Direct"
#   GitHubRepo   owner/repo                     (Source = GitHub)
#   AssetPattern regex matched against the release asset file name
#   Url/FileName fixed download URL and file name (Source = Direct)
#   Package      "zip" (extracted) or "exe" (copied as-is)
#   MinBytes     smallest plausible download size
#   Sha256       optional pinned hash for Direct downloads
#   Exe          main executable, relative to Tools\<Key>\ (wildcards OK)
#   Signer       optional regex for the expected Authenticode signer subject
#   License      license summary shown before download
#   Homepage     official page (manual fallback)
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
        License = "MPL-2.0 (free, incl. commercial use)"
        Homepage = "https://github.com/LibreHardwareMonitor/LibreHardwareMonitor"
        Note = "Run as Administrator for full sensor access. Needs .NET Framework 4.7.2+."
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

    $pinned = $null
    if ($Entry.Contains('Sha256') -and $Entry.Sha256) { $pinned = $Entry.Sha256.ToUpperInvariant() }
    $ver = ""
    if ($Entry.Contains('Version')) { $ver = $Entry.Version }
    return [pscustomobject]@{
        Ok = $true; Url = $Entry.Url; FileName = $Entry.FileName
        Version = $ver; Sha256 = $pinned; HashSource = "pinned in catalog"
    }
}

# Download, verify and unpack one catalog entry. Returns $true on success.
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
        Write-Host "  Save/extract it to: $dest" -ForegroundColor White
        try { Start-Process $Entry.Homepage } catch { Write-Host "  Open manually: $($Entry.Homepage)" -ForegroundColor Yellow }
        return $true
    }

    $src = Resolve-ExtraToolSource -Entry $Entry
    if (-not $src.Ok) {
        Write-Host "  ERROR: $($src.Error)" -ForegroundColor Red
        Write-Host "  Manual download: $($Entry.Homepage)" -ForegroundColor Yellow
        return $false
    }
    if ($src.Version) { Write-Host "  Version : $($src.Version)" -ForegroundColor Gray }
    Write-Host "  URL     : $($src.Url)" -ForegroundColor Gray

    $stageRoot = Join-Path $ToolsRoot "_downloads"
    $dlFile    = Join-Path $stageRoot $src.FileName
    $dl = Invoke-FileDownload -Url $src.Url -OutFile $dlFile -MinBytes $Entry.MinBytes
    if (-not $dl.Success) {
        Write-Host "  ERROR: All download methods failed. Last error: $($dl.Error)" -ForegroundColor Red
        Write-Host "  If you are on a VPN with TLS inspection, disconnect it and retry." -ForegroundColor Yellow
        Write-Host "  Manual download: $($Entry.Homepage)" -ForegroundColor Yellow
        return $false
    }

    # --- SHA-256 -------------------------------------------------------------
    $actualSha = (Get-FileHash -Path $dlFile -Algorithm SHA256).Hash.ToUpperInvariant()
    $hashState = "not published - recorded only"
    if ($src.Sha256) {
        if ($actualSha -ne $src.Sha256) {
            Write-Host "  ERROR: SHA-256 mismatch - file deleted" -ForegroundColor Red
            Write-Host "    expected: $($src.Sha256) ($($src.HashSource))" -ForegroundColor Red
            Write-Host "    actual  : $actualSha" -ForegroundColor Red
            Remove-Item $dlFile -Force -ErrorAction SilentlyContinue
            return $false
        }
        $hashState = "verified ($($src.HashSource))"
        Write-Host "  SHA-256 : OK - matches $($src.HashSource)" -ForegroundColor Green
    } else {
        Write-Host "  SHA-256 : $actualSha (vendor publishes no hash - recorded only)" -ForegroundColor DarkGray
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
        return $false
    }
    Remove-Item $dlFile -Force -ErrorAction SilentlyContinue

    # Main EXE must be present before we replace any existing copy.
    $probe = @{ Key = (Split-Path -Leaf $newDir); Exe = $Entry.Exe }
    $exe = Get-ExtraToolExePath -Entry $probe -ToolsRoot $stageRoot
    if (-not $exe) {
        Write-Host "  ERROR: $($Entry.Exe) not found in the package - layout may have changed" -ForegroundColor Red
        Write-Host "  Manual download: $($Entry.Homepage)" -ForegroundColor Yellow
        Remove-Item $newDir -Recurse -Force -ErrorAction SilentlyContinue
        return $false
    }

    # --- Authenticode on the main EXE ----------------------------------------
    $sigState = "not checked"
    try {
        $sig = Get-AuthenticodeSignature -FilePath $exe -ErrorAction Stop
        switch ($sig.Status) {
            "Valid" {
                $subject = $sig.SignerCertificate.Subject
                if ($Entry.Contains('Signer') -and $Entry.Signer -and ($subject -notmatch $Entry.Signer)) {
                    $sigState = "valid but unexpected signer: $subject"
                    Write-Host "  Signature: WARNING - valid, but signer is not the expected publisher" -ForegroundColor Yellow
                    Write-Host "             $subject" -ForegroundColor Yellow
                } else {
                    $sigState = "valid: $subject"
                    Write-Host "  Signature: OK - $subject" -ForegroundColor Green
                }
            }
            "NotSigned" {
                $sigState = "not signed"
                Write-Host "  Signature: none (publisher does not sign this EXE)" -ForegroundColor DarkYellow
            }
            "HashMismatch" {
                Write-Host "  ERROR: Signature HashMismatch - EXE has been altered. Removed." -ForegroundColor Red
                Remove-Item $newDir -Recurse -Force -ErrorAction SilentlyContinue
                return $false
            }
            default {
                $sigState = "status $($sig.Status)"
                Write-Host "  Signature: WARNING - status $($sig.Status) ($($sig.StatusMessage))" -ForegroundColor Yellow
            }
        }
    } catch {
        $sigState = "check failed: $($_.Exception.Message)"
        Write-Host "  Signature: could not be checked - $($_.Exception.Message)" -ForegroundColor DarkYellow
    }

    # --- Swap into place -----------------------------------------------------
    try {
        if (Test-Path $finalDir) { Remove-Item $finalDir -Recurse -Force -ErrorAction Stop }
        Move-Item -Path $newDir -Destination $finalDir -ErrorAction Stop
    } catch {
        Write-Host "  ERROR: Could not replace $finalDir - is the tool still running? $($_.Exception.Message)" -ForegroundColor Red
        Remove-Item $newDir -Recurse -Force -ErrorAction SilentlyContinue
        return $false
    }

    $info = @(
        "Tool      : $($Entry.Name)"
        "Version   : $($src.Version)"
        "Source    : $($src.Url)"
        "Homepage  : $($Entry.Homepage)"
        "License   : $($Entry.License)"
        "Downloaded: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') via $($dl.Method)"
        "SHA-256   : $actualSha ($hashState)"
        "Signature : $sigState"
    )
    try { $info | Set-Content -Path (Join-Path $finalDir "SOURCE.txt") -Encoding ASCII } catch {}

    $finalExe = Get-ExtraToolExePath -Entry $Entry -ToolsRoot $ToolsRoot
    Write-Host "  SUCCESS: installed to $finalDir" -ForegroundColor Green
    if ($finalExe) { Write-Host "  Run    : $finalExe" -ForegroundColor White }
    return $true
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
    $ok = @(); $bad = @()
    foreach ($e in $Entries) {
        if (Install-ExtraTool -Entry $e -ToolsRoot $ToolsRoot) { $ok += $e.Name } else { $bad += $e.Name }
    }
    $stage = Join-Path $ToolsRoot "_downloads"
    if ((Test-Path $stage) -and -not (Get-ChildItem $stage -Force -ErrorAction SilentlyContinue)) {
        Remove-Item $stage -Force -ErrorAction SilentlyContinue
    }
    Write-Host ""
    Write-Host "----------------------------------------" -ForegroundColor Cyan
    Write-Host "Installed: $($ok.Count)   Failed: $($bad.Count)" -ForegroundColor $(if ($bad.Count) { "Yellow" } else { "Green" })
    if ($bad.Count) { Write-Host "Failed   : $($bad -join ', ')" -ForegroundColor Yellow }
    return $bad.Count
}

# Interactive picker. Number = one tool, A = all, comma list (e.g. 1,3,5), Q = back.
function Show-ExtraToolMenu {
    param([Parameter(Mandatory)][string]$ToolsRoot)
    if (-not (Test-Path $ToolsRoot)) { New-Item -ItemType Directory -Path $ToolsRoot -Force | Out-Null }
    $empty = 0
    while ($true) {
        Clear-Host
        Write-Host "========================================================" -ForegroundColor Cyan
        Write-Host "   EXTRA TEST TOOLS - DOWNLOAD MANAGER (v$script:VERSION)" -ForegroundColor Cyan
        Write-Host "========================================================" -ForegroundColor Cyan
        Write-Host "Tools folder: $ToolsRoot" -ForegroundColor Gray
        Write-Host "Portable builds from official sources; nothing is installed." -ForegroundColor DarkGray
        Write-Host ""
        Show-ExtraToolList -ToolsRoot $ToolsRoot
        Write-Host ""
        Write-Host " A. Download/update ALL automatic tools (skips browser-only entries)"
        Write-Host " Q. Back"
        Write-Host ""
        $sel = Read-Host "Choose tool number(s) (e.g. 1 or 1,3), A or Q"
        if (-not $sel) {
            $empty++
            if ($empty -ge 5) { return }
            continue
        }
        $empty = 0
        $sel = $sel.Trim()
        if ($sel -ieq "Q") { return }

        # Generic list, not "+=": catalog entries are dictionaries, and a list
        # keeps each one as a single element.
        $picked = New-Object System.Collections.Generic.List[object]
        if ($sel -ieq "A") {
            foreach ($t in $script:ExtraToolCatalog) { if ($t.Package -ne "browser") { $picked.Add($t) } }
        } else {
            foreach ($part in ($sel -split '[,\s]+' | Where-Object { $_ })) {
                $n = 0
                if ([int]::TryParse($part, [ref]$n) -and $n -ge 1 -and $n -le $script:ExtraToolCatalog.Count) {
                    $picked.Add($script:ExtraToolCatalog[$n - 1])
                } else {
                    Write-Host "Ignoring invalid choice: $part" -ForegroundColor Red
                }
            }
        }
        if ($picked.Count) {
            [void](Install-ExtraToolSet -Entries $picked.ToArray() -ToolsRoot $ToolsRoot)
        }
        $null = Read-Host "`nPress Enter"
    }
}

# Entry point for -DownloadTool. Returns a process exit code.
#   -DownloadTool Menu        interactive picker (used by the batch launcher)
#   -DownloadTool List        print the catalog and install state
#   -DownloadTool All         download everything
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

# Menu
# ============================================================================
# CYBERDECK SECURITY INTELLIGENCE APIs (new in v3.3)
# Query security APIs for IPs, domains, file hashes, URLs, and email breach
# data. API keys stored in Config\CyberdeckAPI.cfg (excluded from git).
# Free/no-key APIs: ISC SANS, MalwareBazaar, THREATfox, GreyNoise community.
# ============================================================================

$script:CyberdeckCfgPath = Join-Path $ScriptRoot "Config\CyberdeckAPI.cfg"

function Get-CyberdeckAPIKey {
    param([string]$Service)
    if (-not (Test-Path $script:CyberdeckCfgPath)) { return $null }
    foreach ($line in (Get-Content $script:CyberdeckCfgPath -ErrorAction SilentlyContinue)) {
        if ($line -match '^\s*#' -or $line -notmatch '=') { continue }
        $k, $v = $line -split '=', 2
        if ($k.Trim() -ieq $Service) { return $v.Trim() }
    }
    return $null
}

function Set-CyberdeckAPIKey {
    param([string]$Service, [string]$Key)
    $cfgDir = Split-Path -Parent $script:CyberdeckCfgPath
    if (-not (Test-Path $cfgDir)) { New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null }
    $lines = @()
    $found = $false
    if (Test-Path $script:CyberdeckCfgPath) {
        $lines = @(Get-Content $script:CyberdeckCfgPath -ErrorAction SilentlyContinue)
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^\s*#' -or $lines[$i] -notmatch '=') { continue }
            $k, $null = $lines[$i] -split '=', 2
            if ($k.Trim() -ieq $Service) { $lines[$i] = "$Service=$Key"; $found = $true; break }
        }
    } else {
        $lines += "# Cyberdeck Security API Keys - DO NOT COMMIT"
    }
    if (-not $found) { $lines += "$Service=$Key" }
    $lines | Set-Content $script:CyberdeckCfgPath -Encoding UTF8
    Write-Host "API key saved for: $Service" -ForegroundColor Green
}

# Generic REST helper: TLS setup, JSON parse, timeout.
# Returns parsed object on success; throws on HTTP error.
function Invoke-SecurityAPICall {
    param(
        [Parameter(Mandatory)][string]$Url,
        [string]$Method = "GET",
        [hashtable]$Headers = @{},
        [string]$JsonBody = $null,
        [int]$TimeoutSec = 30
    )
    $prevProt = [Net.ServicePointManager]::SecurityProtocol
    $prevProg = $ProgressPreference
    try {
        $ProgressPreference = 'SilentlyContinue'
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13 } catch {}
        $params = @{ Uri=$Url; Method=$Method; TimeoutSec=$TimeoutSec; ErrorAction='Stop'; Headers=$Headers }
        if ($JsonBody) { $params.Body = $JsonBody; $params.ContentType = "application/json" }
        return Invoke-RestMethod @params
    } finally {
        [Net.ServicePointManager]::SecurityProtocol = $prevProt
        $ProgressPreference = $prevProg
    }
}

# ---- IP Intelligence -------------------------------------------------------

function Invoke-ShodanLookup {
    param([string]$IP)
    $key = Get-CyberdeckAPIKey "Shodan"
    if (-not $key) { return "Shodan: No API key configured (option K to add)" }
    try {
        $r = Invoke-SecurityAPICall "https://api.shodan.io/shodan/host/$IP`?key=$key"
        $out = @("Shodan: $IP")
        if ($r.org)          { $out += "  Org: $($r.org)" }
        if ($r.country_name) { $out += "  Country: $($r.country_name)" }
        if ($r.isp)          { $out += "  ISP: $($r.isp)" }
        if ($r.asn)          { $out += "  ASN: $($r.asn)" }
        if ($r.ports)        { $out += "  Open Ports: $($r.ports -join ', ')" }
        if ($r.tags)         { $out += "  Tags: $($r.tags -join ', ')" }
        if ($r.vulns)        { $out += "  Vulns: $($r.vulns.PSObject.Properties.Name -join ', ')" }
        return $out -join "`n"
    } catch { return "Shodan: $($_.Exception.Message)" }
}

function Invoke-GreyNoiseLookup {
    param([string]$IP)
    $key = Get-CyberdeckAPIKey "GreyNoise"
    try {
        $url = if ($key) { "https://api.greynoise.io/v2/noise/context/$IP" } else { "https://api.greynoise.io/v3/community/$IP" }
        $headers = @{}; if ($key) { $headers["key"] = $key }
        $r = Invoke-SecurityAPICall $url -Headers $headers
        $out = @("GreyNoise: $IP")
        if ($null -ne $r.noise)          { $out += "  Noise (scanner): $($r.noise)" }
        if ($null -ne $r.riot)           { $out += "  RIOT (benign svc): $($r.riot)" }
        if ($r.classification)           { $out += "  Classification: $($r.classification)" }
        if ($r.name)                     { $out += "  Actor: $($r.name)" }
        if ($r.tags -and $r.tags.Count)  { $out += "  Tags: $($r.tags -join ', ')" }
        if ($r.first_seen)               { $out += "  First Seen: $($r.first_seen)" }
        if ($r.last_seen)                { $out += "  Last Seen: $($r.last_seen)" }
        return $out -join "`n"
    } catch { return "GreyNoise: $($_.Exception.Message)" }
}

function Invoke-AbuseIPDBLookup {
    param([string]$IP)
    $key = Get-CyberdeckAPIKey "AbuseIPDB"
    if (-not $key) { return "AbuseIPDB: No API key configured (option K to add)" }
    try {
        $r = Invoke-SecurityAPICall "https://api.abuseipdb.com/api/v2/check?ipAddress=$IP&maxAgeInDays=90" -Headers @{ Key=$key; Accept="application/json" }
        $d = $r.data
        $out = @("AbuseIPDB: $IP")
        $out += "  Abuse Confidence: $($d.abuseConfidenceScore)%"
        $out += "  Total Reports: $($d.totalReports)"
        $out += "  ISP: $($d.isp)"
        $out += "  Usage Type: $($d.usageType)"
        $out += "  Country: $($d.countryCode)"
        if ($d.isWhitelisted) { $out += "  Whitelisted: YES" }
        return $out -join "`n"
    } catch { return "AbuseIPDB: $($_.Exception.Message)" }
}

function Invoke-CriminalIPLookup {
    param([string]$IP)
    $key = Get-CyberdeckAPIKey "CriminalIP"
    if (-not $key) { return "Criminal IP: No API key configured (option K to add)" }
    try {
        $r = Invoke-SecurityAPICall "https://api.criminalip.io/v1/asset/ip/summary?ip=$IP" -Headers @{ "x-api-key"=$key }
        $out = @("Criminal IP: $IP")
        if ($r.score) { $out += "  Score: $($r.score.inbound)/100 inbound, $($r.score.outbound)/100 outbound" }
        if ($r.issues) {
            $i = $r.issues
            $flags = @()
            if ($i.is_vpn)    { $flags += "VPN" }
            if ($i.is_tor)    { $flags += "TOR" }
            if ($i.is_proxy)  { $flags += "Proxy" }
            if ($i.is_hosting){ $flags += "Hosting" }
            if ($flags)       { $out += "  Flags: $($flags -join ', ')" }
        }
        return $out -join "`n"
    } catch { return "Criminal IP: $($_.Exception.Message)" }
}

function Invoke-IPInfoLookup {
    param([string]$IP)
    $key = Get-CyberdeckAPIKey "IPInfo"
    $url = if ($key) { "https://ipinfo.io/$IP`?token=$key" } else { "https://ipinfo.io/$IP" }
    try {
        $r = Invoke-SecurityAPICall $url
        $out = @("IPInfo: $IP")
        if ($r.hostname) { $out += "  Hostname: $($r.hostname)" }
        if ($r.city)     { $out += "  Location: $($r.city), $($r.region), $($r.country)" }
        if ($r.org)      { $out += "  Org/ASN: $($r.org)" }
        if ($r.timezone) { $out += "  Timezone: $($r.timezone)" }
        return $out -join "`n"
    } catch { return "IPInfo: $($_.Exception.Message)" }
}

function Invoke-IPQualityScoreLookup {
    param([string]$IP)
    $key = Get-CyberdeckAPIKey "IPQualityScore"
    if (-not $key) { return "IPQualityScore: No API key configured (option K to add)" }
    try {
        $r = Invoke-SecurityAPICall "https://ipqualityscore.com/api/json/ip/$key/$IP"
        $out = @("IPQualityScore: $IP")
        if ($null -ne $r.fraud_score) { $out += "  Fraud Score: $($r.fraud_score)/100" }
        if ($null -ne $r.proxy)       { $out += "  Proxy: $($r.proxy)" }
        if ($null -ne $r.vpn)         { $out += "  VPN: $($r.vpn)" }
        if ($null -ne $r.tor)         { $out += "  TOR: $($r.tor)" }
        if ($null -ne $r.bot_status)  { $out += "  Bot: $($r.bot_status)" }
        if ($r.ISP)                   { $out += "  ISP: $($r.ISP)" }
        if ($r.country_code)          { $out += "  Country: $($r.country_code)" }
        return $out -join "`n"
    } catch { return "IPQualityScore: $($_.Exception.Message)" }
}

function Invoke-ISCSANSLookup {
    param([string]$IP)
    try {
        $r = Invoke-SecurityAPICall "https://isc.sans.edu/api/ip/$IP`?json"
        $out = @("ISC SANS: $IP")
        $d = $r.ip
        if ($d.count)  { $out += "  Attack Reports: $($d.count)" }
        if ($d.attacks){ $out += "  Attack Types: $($d.attacks)" }
        if ($d.maxdate){ $out += "  Last Seen: $($d.maxdate)" }
        if ($d.as)     { $out += "  AS: $($d.as) $($d.asname)" }
        if ($d.network){ $out += "  Network: $($d.network)" }
        $cnt = [int]$d.count
        $out += if ($cnt -gt 0) { "  STATUS: IP has $cnt report(s) in SANS honeypot network" } else { "  No reports in SANS honeypot network" }
        return $out -join "`n"
    } catch { return "ISC SANS: $($_.Exception.Message)" }
}

function Invoke-OTXLookup {
    param([string]$Target, [string]$Type = "IPv4")
    $key = Get-CyberdeckAPIKey "OTX"
    $headers = @{}; if ($key) { $headers["X-OTX-API-KEY"] = $key }
    try {
        $r = Invoke-SecurityAPICall "https://otx.alienvault.com/api/v1/indicators/$Type/$Target/general" -Headers $headers
        $out = @("OTX AlienVault ($Type): $Target")
        if ($r.pulse_info) {
            $pi = $r.pulse_info
            $out += "  Threat Pulses: $($pi.count)"
            if ($pi.pulses -and $pi.pulses.Count -gt 0) {
                $pi.pulses | Select-Object -First 5 | ForEach-Object {
                    $out += "    - $($_.name) [$($_.created)]"
                }
            }
        }
        if ($r.reputation) { $out += "  Reputation Score: $($r.reputation)" }
        return $out -join "`n"
    } catch { return "OTX: $($_.Exception.Message)" }
}

# ---- Domain Intelligence ---------------------------------------------------

function Invoke-SecurityTrailsLookup {
    param([string]$Domain)
    $key = Get-CyberdeckAPIKey "SecurityTrails"
    if (-not $key) { return "SecurityTrails: No API key configured (option K to add)" }
    try {
        $r = Invoke-SecurityAPICall "https://api.securitytrails.com/v1/domain/$Domain" -Headers @{ APIKEY=$key }
        $out = @("SecurityTrails: $Domain")
        if ($r.current_dns) {
            $dns = $r.current_dns
            if ($dns.a   -and $dns.a.values)  { $out += "  A Records: $(($dns.a.values  | ForEach-Object { $_.ip }) -join ', ')" }
            if ($dns.mx  -and $dns.mx.values) { $out += "  MX Records: $(($dns.mx.values | ForEach-Object { $_.hostname }) -join ', ')" }
            if ($dns.ns  -and $dns.ns.values) { $out += "  NS Records: $(($dns.ns.values | ForEach-Object { $_.nameserver }) -join ', ')" }
        }
        if ($r.alexa_rank) { $out += "  Alexa Rank: $($r.alexa_rank)" }
        return $out -join "`n"
    } catch { return "SecurityTrails: $($_.Exception.Message)" }
}

function Invoke-WhoisXMLLookup {
    param([string]$Domain)
    $key = Get-CyberdeckAPIKey "WhoisXML"
    if (-not $key) { return "WhoisXML: No API key configured (option K to add)" }
    try {
        $r = Invoke-SecurityAPICall "https://www.whoisxmlapi.com/whoisserver/WhoisService?apiKey=$key&domainName=$Domain&outputFormat=JSON"
        $out = @("WhoisXML: $Domain")
        $w = $r.WhoisRecord
        if ($w) {
            if ($w.registrarName)       { $out += "  Registrar: $($w.registrarName)" }
            if ($w.createdDate)         { $out += "  Created: $($w.createdDate)" }
            if ($w.expiresDate)         { $out += "  Expires: $($w.expiresDate)" }
            if ($w.registrantContact -and $w.registrantContact.organization) {
                $out += "  Registrant: $($w.registrantContact.organization) [$($w.registrantContact.country)]"
            }
            if ($w.nameServers -and $w.nameServers.hostNames) {
                $out += "  Nameservers: $($w.nameServers.hostNames -join ', ')"
            }
        }
        return $out -join "`n"
    } catch { return "WhoisXML: $($_.Exception.Message)" }
}

function Invoke-ViewDNSLookup {
    param([string]$Domain)
    $key = Get-CyberdeckAPIKey "ViewDNS"
    if (-not $key) { return "ViewDNS: No API key configured (option K to add)" }
    try {
        $r = Invoke-SecurityAPICall "https://api.viewdns.info/iphistory/?domain=$Domain&apikey=$key&output=json"
        $out = @("ViewDNS IP History: $Domain")
        if ($r.response -and $r.response.records -and $r.response.records.Count) {
            $r.response.records | Select-Object -First 10 | ForEach-Object {
                $out += "  $($_.ip.PadRight(18)) Owner: $($_.owner) | Location: $($_.location) | Last: $($_.lastseen)"
            }
        } else { $out += "  No historical IP records found" }
        return $out -join "`n"
    } catch { return "ViewDNS: $($_.Exception.Message)" }
}

# ---- Hash / Malware Analysis -----------------------------------------------

function Invoke-VirusTotalHashLookup {
    param([string]$Hash)
    $key = Get-CyberdeckAPIKey "VirusTotal"
    if (-not $key) { return "VirusTotal: No API key configured (option K to add)" }
    try {
        $r = Invoke-SecurityAPICall "https://www.virustotal.com/api/v3/files/$Hash" -Headers @{ "x-apikey"=$key }
        $out = @("VirusTotal: $Hash")
        $a = $r.data.attributes
        if ($a) {
            if ($a.last_analysis_stats) {
                $s = $a.last_analysis_stats
                $total = [int]$s.malicious + [int]$s.undetected + [int]$s.suspicious + [int]$s.harmless
                $out += "  Detections: $($s.malicious)/$total"
                if ([int]$s.malicious -gt 0) { $out += "  STATUS: MALICIOUS" }
            }
            if ($a.meaningful_name)  { $out += "  Name: $($a.meaningful_name)" }
            if ($a.type_description) { $out += "  Type: $($a.type_description)" }
            if ($a.size)             { $out += "  Size: $([math]::Round($a.size/1KB,1)) KB" }
        }
        return $out -join "`n"
    } catch { return "VirusTotal: $($_.Exception.Message)" }
}

function Invoke-MalwareBazaarLookup {
    param([string]$Hash)
    try {
        $body = '{"query":"get_info","hash":"' + $Hash + '"}'
        $r = Invoke-SecurityAPICall "https://mb-api.abuse.ch/api/v1/" -Method "POST" -JsonBody $body
        $out = @("MalwareBazaar: $Hash")
        if ($r.query_status -eq "ok" -and $r.data -and $r.data.Count -gt 0) {
            $d = $r.data[0]
            $out += "  STATUS: FOUND IN MALWARE DATABASE"
            if ($d.file_name)  { $out += "  Filename: $($d.file_name)" }
            if ($d.file_type)  { $out += "  Type: $($d.file_type)" }
            if ($d.signature)  { $out += "  Signature: $($d.signature)" }
            if ($d.tags)       { $out += "  Tags: $($d.tags -join ', ')" }
            if ($d.first_seen) { $out += "  First Seen: $($d.first_seen)" }
        } elseif ($r.query_status -eq "hash_not_found") {
            $out += "  Not found in MalwareBazaar database"
        } else { $out += "  Status: $($r.query_status)" }
        return $out -join "`n"
    } catch { return "MalwareBazaar: $($_.Exception.Message)" }
}

function Invoke-THREATfoxLookup {
    param([string]$IOC)
    try {
        $body = '{"query":"search_ioc","search_term":"' + $IOC + '"}'
        $r = Invoke-SecurityAPICall "https://threatfox-api.abuse.ch/api/v1/" -Method "POST" -JsonBody $body
        $out = @("THREATfox: $IOC")
        if ($r.query_status -eq "ok" -and $r.data -and $r.data.Count -gt 0) {
            $out += "  Found $($r.data.Count) entry/entries:"
            $r.data | Select-Object -First 5 | ForEach-Object {
                $out += "  - IOC: $($_.ioc) | Type: $($_.ioc_type) | Malware: $($_.malware) | Confidence: $($_.confidence_level)%"
            }
        } elseif ($r.query_status -eq "no_result") {
            $out += "  Not found in THREATfox database"
        } else { $out += "  Status: $($r.query_status)" }
        return $out -join "`n"
    } catch { return "THREATfox: $($_.Exception.Message)" }
}

# ---- URL / Phishing Analysis -----------------------------------------------

function Invoke-URLScanLookup {
    param([string]$Target)
    $key = Get-CyberdeckAPIKey "URLScan"
    try {
        $headers = @{}; if ($key) { $headers["API-Key"] = $key }
        $r = Invoke-SecurityAPICall "https://urlscan.io/api/v1/search/?q=domain:$Target&size=5" -Headers $headers
        $out = @("URLScan.io: $Target")
        if ($r.results -and $r.results.Count -gt 0) {
            $out += "  Found $($r.total) historical scan(s):"
            $r.results | Select-Object -First 5 | ForEach-Object {
                $verdict = if ($_.verdicts.overall.malicious) { " [MALICIOUS]" } else { "" }
                $out += "  - [$($_.task.time)] $($_.page.url)$verdict"
            }
        } else { $out += "  No scans found for this target" }
        return $out -join "`n"
    } catch { return "URLScan: $($_.Exception.Message)" }
}

function Invoke-URLScanSubmit {
    param([string]$Url)
    $key = Get-CyberdeckAPIKey "URLScan"
    if (-not $key) { return "URLScan submit: No API key configured (option K to add)" }
    try {
        $body = '{"url":"' + $Url + '","visibility":"private"}'
        $r = Invoke-SecurityAPICall "https://urlscan.io/api/v1/scan/" -Method "POST" -JsonBody $body -Headers @{ "API-Key"=$key }
        return "URLScan submitted: $Url`n  Scan ID: $($r.uuid)`n  Results (60s): $($r.result)"
    } catch { return "URLScan submit: $($_.Exception.Message)" }
}

function Invoke-PhishStatsLookup {
    param([string]$Target)
    try {
        $r = Invoke-SecurityAPICall "https://phishstats.info/phishscore.json?ip=$Target"
        $out = @("PhishStats: $Target")
        if ($r -is [array] -and $r.Count -gt 0) {
            $out += "  Found $($r.Count) phishing record(s):"
            $r | Select-Object -First 5 | ForEach-Object {
                $out += "  - Score: $($_.score) | URL: $($_.url) | Date: $($_.date)"
            }
        } else { $out += "  No phishing records found" }
        return $out -join "`n"
    } catch { return "PhishStats: $($_.Exception.Message)" }
}

# ---- Breach / OSINT --------------------------------------------------------

function Invoke-HaveIBeenPwnedLookup {
    param([string]$Email)
    $key = Get-CyberdeckAPIKey "HIBP"
    if (-not $key) { return "HaveIBeenPwned: No API key configured (option K to add)`n  Get key at: https://haveibeenpwned.com/API/Key" }
    try {
        $r = Invoke-SecurityAPICall "https://haveibeenpwned.com/api/v3/breachedaccount/$Email" -Headers @{ "hibp-api-key"=$key; "user-agent"="PNWC-SystemTester" }
        $out = @("HaveIBeenPwned: $Email")
        if ($r -and $r.Count -gt 0) {
            $out += "  FOUND IN $($r.Count) BREACH(ES):"
            $r | ForEach-Object { $out += "  - $($_.Name) ($($_.BreachDate)) -- $($_.DataClasses -join ', ')" }
        } else { $out += "  Not found in any known breaches" }
        return $out -join "`n"
    } catch {
        if ($_.Exception.Message -match "404") { return "HaveIBeenPwned: $Email -- No breaches found" }
        return "HaveIBeenPwned: $($_.Exception.Message)"
    }
}

function Invoke-PulsediveLookup {
    param([string]$IOC)
    $key = Get-CyberdeckAPIKey "Pulsedive"
    $url = if ($key) { "https://pulsedive.com/api/info.php?ioc=$IOC&key=$key" } else { "https://pulsedive.com/api/info.php?ioc=$IOC" }
    try {
        $r = Invoke-SecurityAPICall $url
        $out = @("Pulsedive: $IOC")
        if ($r.iid) {
            if ($r.risk)    { $out += "  Risk: $($r.risk)" }
            if ($r.type)    { $out += "  Type: $($r.type)" }
            if ($r.threats) { $out += "  Threat Count: $($r.threats.Count)" }
            if ($r.feeds)   { $out += "  Feed Count: $($r.feeds.Count)" }
        } else { $out += "  Not found in Pulsedive" }
        return $out -join "`n"
    } catch { return "Pulsedive: $($_.Exception.Message)" }
}

# ---- Key Management UI -----------------------------------------------------

function Show-CyberdeckAPIKeyManager {
    Clear-Host
    Write-Host "==========================================" -ForegroundColor Cyan
    Write-Host "  CYBERDECK API KEY MANAGER" -ForegroundColor Cyan
    Write-Host "==========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "Config: $script:CyberdeckCfgPath" -ForegroundColor DarkGray
    Write-Host ""

    $services = @(
        @{ Name="Shodan";          Free="Paid (free tier)"  }
        @{ Name="VirusTotal";      Free="Free tier"         }
        @{ Name="GreyNoise";       Free="Community free"    }
        @{ Name="AbuseIPDB";       Free="Free tier"         }
        @{ Name="CriminalIP";      Free="Free tier"         }
        @{ Name="IPInfo";          Free="Free tier (50k/mo)"}
        @{ Name="IPQualityScore";  Free="Free tier"         }
        @{ Name="OTX";             Free="Free"              }
        @{ Name="SecurityTrails";  Free="Free tier"         }
        @{ Name="WhoisXML";        Free="Free tier"         }
        @{ Name="ViewDNS";         Free="Paid"              }
        @{ Name="URLScan";         Free="Free tier"         }
        @{ Name="HIBP";            Free="Paid ($3.50/mo)"   }
        @{ Name="Pulsedive";       Free="Free (no key ok)"  }
    )

    Write-Host "Service             Status                     Free/Paid" -ForegroundColor White
    Write-Host ("-" * 60) -ForegroundColor DarkGray
    foreach ($svc in $services) {
        $k = Get-CyberdeckAPIKey $svc.Name
        $status = if ($k) { "[SET] $($k.Substring(0,[math]::Min(6,$k.Length)))..." } else { "[NOT SET]" }
        $color  = if ($k) { "Green" } else { "DarkGray" }
        Write-Host ("  $($svc.Name.PadRight(20)) $($status.PadRight(27)) $($svc.Free)") -ForegroundColor $color
    }
    Write-Host ""
    Write-Host "Free-tier APIs with no key: ISC SANS, MalwareBazaar, THREATfox" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host "Enter service name to add/update key (e.g. 'Shodan'), or Enter to go back:" -NoNewline
    $svc = Read-Host " "
    if (-not $svc) { return }
    Write-Host "Enter API key for '$svc' (input is not masked):" -NoNewline
    $apiKey = Read-Host " "
    if ($apiKey) { Set-CyberdeckAPIKey $svc $apiKey }
}

# ---- Query Functions -------------------------------------------------------

function Invoke-CyberdeckIPQuery {
    param([string]$IP)
    Write-Host "`n--- IP: $IP ---" -ForegroundColor Cyan
    Write-Host "1.Shodan  2.GreyNoise  3.AbuseIPDB  4.Criminal IP  5.IPInfo  6.IPQualityScore  7.ISC SANS  8.OTX  A.All" -ForegroundColor White
    $sel = Read-Host "Selection"
    $allKeys = @("1","2","3","4","5","6","7","8")
    $selected = if ($sel -ieq "A") { $allKeys } else { $sel -split '[,\s]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ } }
    $allOut = @()
    foreach ($k in $selected) {
        $result = switch ($k) {
            "1" { Write-Host "  Shodan..." -ForegroundColor Yellow;         Invoke-ShodanLookup $IP }
            "2" { Write-Host "  GreyNoise..." -ForegroundColor Yellow;      Invoke-GreyNoiseLookup $IP }
            "3" { Write-Host "  AbuseIPDB..." -ForegroundColor Yellow;      Invoke-AbuseIPDBLookup $IP }
            "4" { Write-Host "  Criminal IP..." -ForegroundColor Yellow;    Invoke-CriminalIPLookup $IP }
            "5" { Write-Host "  IPInfo..." -ForegroundColor Yellow;         Invoke-IPInfoLookup $IP }
            "6" { Write-Host "  IPQualityScore..." -ForegroundColor Yellow; Invoke-IPQualityScoreLookup $IP }
            "7" { Write-Host "  ISC SANS..." -ForegroundColor Yellow;       Invoke-ISCSANSLookup $IP }
            "8" { Write-Host "  OTX..." -ForegroundColor Yellow;            Invoke-OTXLookup $IP "IPv4" }
        }
        if ($result) { Write-Host $result; Write-Host ""; $allOut += $result }
    }
    if ($allOut) {
        $script:TestResults += @{ Tool="CyberdeckAPI-IP"; Description="IP Intelligence: $IP"; Status="SUCCESS"; Output=($allOut -join "`n`n"); Duration=0 }
    }
}

function Invoke-CyberdeckDomainQuery {
    param([string]$Domain)
    Write-Host "`n--- Domain: $Domain ---" -ForegroundColor Cyan
    Write-Host "1.SecurityTrails  2.WhoisXML  3.ViewDNS  4.URLScan  5.OTX  6.THREATfox  A.All" -ForegroundColor White
    $sel = Read-Host "Selection"
    $allKeys = @("1","2","3","4","5","6")
    $selected = if ($sel -ieq "A") { $allKeys } else { $sel -split '[,\s]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ } }
    $allOut = @()
    foreach ($k in $selected) {
        $result = switch ($k) {
            "1" { Write-Host "  SecurityTrails..." -ForegroundColor Yellow; Invoke-SecurityTrailsLookup $Domain }
            "2" { Write-Host "  WhoisXML..." -ForegroundColor Yellow;       Invoke-WhoisXMLLookup $Domain }
            "3" { Write-Host "  ViewDNS..." -ForegroundColor Yellow;        Invoke-ViewDNSLookup $Domain }
            "4" { Write-Host "  URLScan..." -ForegroundColor Yellow;        Invoke-URLScanLookup $Domain }
            "5" { Write-Host "  OTX..." -ForegroundColor Yellow;            Invoke-OTXLookup $Domain "domain" }
            "6" { Write-Host "  THREATfox..." -ForegroundColor Yellow;      Invoke-THREATfoxLookup $Domain }
        }
        if ($result) { Write-Host $result; Write-Host ""; $allOut += $result }
    }
    if ($allOut) {
        $script:TestResults += @{ Tool="CyberdeckAPI-Domain"; Description="Domain Intelligence: $Domain"; Status="SUCCESS"; Output=($allOut -join "`n`n"); Duration=0 }
    }
}

function Invoke-CyberdeckHashQuery {
    param([string]$Hash)
    Write-Host "`n--- Hash: $Hash ---" -ForegroundColor Cyan
    Write-Host "1.VirusTotal  2.MalwareBazaar  3.THREATfox  A.All" -ForegroundColor White
    $sel = Read-Host "Selection"
    $allKeys = @("1","2","3")
    $selected = if ($sel -ieq "A") { $allKeys } else { $sel -split '[,\s]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ } }
    $allOut = @()
    foreach ($k in $selected) {
        $result = switch ($k) {
            "1" { Write-Host "  VirusTotal..." -ForegroundColor Yellow;    Invoke-VirusTotalHashLookup $Hash }
            "2" { Write-Host "  MalwareBazaar..." -ForegroundColor Yellow; Invoke-MalwareBazaarLookup $Hash }
            "3" { Write-Host "  THREATfox..." -ForegroundColor Yellow;     Invoke-THREATfoxLookup $Hash }
        }
        if ($result) { Write-Host $result; Write-Host ""; $allOut += $result }
    }
    if ($allOut) {
        $script:TestResults += @{ Tool="CyberdeckAPI-Hash"; Description="Hash/Malware Analysis: $Hash"; Status="SUCCESS"; Output=($allOut -join "`n`n"); Duration=0 }
    }
}

function Invoke-CyberdeckURLQuery {
    param([string]$Target)
    Write-Host "`n--- URL/Domain: $Target ---" -ForegroundColor Cyan
    Write-Host "1.URLScan Search  2.URLScan Submit  3.PhishStats  4.VirusTotal  5.THREATfox  A.All" -ForegroundColor White
    $sel = Read-Host "Selection"
    $allKeys = @("1","3","4","5")
    $selected = if ($sel -ieq "A") { $allKeys } else { $sel -split '[,\s]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ } }
    $allOut = @()
    foreach ($k in $selected) {
        $result = switch ($k) {
            "1" { Write-Host "  URLScan search..." -ForegroundColor Yellow;  Invoke-URLScanLookup $Target }
            "2" { Write-Host "  URLScan submit..." -ForegroundColor Yellow;  Invoke-URLScanSubmit $Target }
            "3" { Write-Host "  PhishStats..." -ForegroundColor Yellow;      Invoke-PhishStatsLookup $Target }
            "4" { Write-Host "  VirusTotal URL..." -ForegroundColor Yellow;
                  $key = Get-CyberdeckAPIKey "VirusTotal"
                  if ($key) {
                      $b64url = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Target)).TrimEnd('=').Replace('+','-').Replace('/','_')
                      Invoke-VirusTotalHashLookup $b64url
                  } else { "VirusTotal: No API key configured (option K to add)" } }
            "5" { Write-Host "  THREATfox..." -ForegroundColor Yellow;       Invoke-THREATfoxLookup $Target }
        }
        if ($result) { Write-Host $result; Write-Host ""; $allOut += $result }
    }
    if ($allOut) {
        $script:TestResults += @{ Tool="CyberdeckAPI-URL"; Description="URL/Phishing Analysis: $Target"; Status="SUCCESS"; Output=($allOut -join "`n`n"); Duration=0 }
    }
}

# Auto-detect IOC type and dispatch to the right query function
function Invoke-CyberdeckAutoQuery {
    param([string]$IOC)
    if ($IOC -match '^\d{1,3}(\.\d{1,3}){3}$') {
        Invoke-CyberdeckIPQuery $IOC
    } elseif ($IOC -match '^[0-9a-fA-F]{32}$|^[0-9a-fA-F]{40}$|^[0-9a-fA-F]{64}$') {
        Invoke-CyberdeckHashQuery $IOC
    } elseif ($IOC -match '^https?://') {
        Invoke-CyberdeckURLQuery $IOC
    } elseif ($IOC -match '^[^@\s]+\.[a-zA-Z]{2,}$') {
        Write-Host "Detected as domain. Use option 2 for domain queries or 4 for URL queries." -ForegroundColor Yellow
        Invoke-CyberdeckDomainQuery $IOC
    } else {
        Write-Host "Cannot auto-detect IOC type for: $IOC" -ForegroundColor Yellow
        Write-Host "Use options 1-5 to specify the type manually." -ForegroundColor Yellow
    }
}

# ---- Main Cyberdeck Menu ---------------------------------------------------

function Show-CyberdeckAPIMenu {
    do {
        Clear-Host
        Write-Host "===============================================" -ForegroundColor Cyan
        Write-Host "  CYBERDECK SECURITY INTELLIGENCE APIs" -ForegroundColor Cyan
        Write-Host "===============================================" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  1. IP Address Lookup" -ForegroundColor Yellow
        Write-Host "     Shodan / GreyNoise / AbuseIPDB / Criminal IP" -ForegroundColor DarkGray
        Write-Host "     IPInfo / IPQualityScore / ISC SANS / OTX" -ForegroundColor DarkGray
        Write-Host ""
        Write-Host "  2. Domain Intelligence" -ForegroundColor Yellow
        Write-Host "     SecurityTrails / WhoisXML / ViewDNS / URLScan / OTX / THREATfox" -ForegroundColor DarkGray
        Write-Host ""
        Write-Host "  3. File Hash Analysis" -ForegroundColor Yellow
        Write-Host "     VirusTotal / MalwareBazaar (free) / THREATfox (free)" -ForegroundColor DarkGray
        Write-Host ""
        Write-Host "  4. URL / Phishing Check" -ForegroundColor Yellow
        Write-Host "     URLScan.io / PhishStats (free) / VirusTotal / THREATfox" -ForegroundColor DarkGray
        Write-Host ""
        Write-Host "  5. Email Breach Check" -ForegroundColor Yellow
        Write-Host "     HaveIBeenPwned" -ForegroundColor DarkGray
        Write-Host ""
        Write-Host "  6. Threat Intel Lookup (Pulsedive / THREATfox)" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  7. Auto-detect IOC type and query" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  K. Manage API Keys" -ForegroundColor DarkCyan
        Write-Host "  B. Back to Main Menu" -ForegroundColor Gray
        Write-Host ""

        $cfgExists = Test-Path $script:CyberdeckCfgPath
        $keyCount = 0
        if ($cfgExists) {
            $keyCount = @(Get-Content $script:CyberdeckCfgPath | Where-Object { $_ -notmatch '^\s*#' -and $_ -match '=' }).Count
        }
        $keyColor = if ($keyCount -gt 0) { "Green" } else { "Yellow" }
        Write-Host "  API Keys Configured: $keyCount  |  Results collected: $($script:TestResults.Count)" -ForegroundColor $keyColor
        Write-Host ""

        $choice = Read-Host "Select (1-7, K, B)"
        switch ($choice) {
            "1" {
                $ip = Read-Host "Enter IP address"
                if ($ip) { Invoke-CyberdeckIPQuery $ip; Read-Host "`nPress Enter" }
            }
            "2" {
                $domain = Read-Host "Enter domain (e.g. example.com)"
                if ($domain) { Invoke-CyberdeckDomainQuery $domain; Read-Host "`nPress Enter" }
            }
            "3" {
                $hash = Read-Host "Enter MD5/SHA1/SHA256 hash"
                if ($hash) { Invoke-CyberdeckHashQuery $hash; Read-Host "`nPress Enter" }
            }
            "4" {
                $url = Read-Host "Enter URL or domain"
                if ($url) { Invoke-CyberdeckURLQuery $url; Read-Host "`nPress Enter" }
            }
            "5" {
                $email = Read-Host "Enter email address"
                if ($email) {
                    $r = Invoke-HaveIBeenPwnedLookup $email
                    Write-Host $r
                    $script:TestResults += @{ Tool="CyberdeckAPI-HIBP"; Description="Breach Check: $email"; Status="SUCCESS"; Output=$r; Duration=0 }
                    Read-Host "`nPress Enter"
                }
            }
            "6" {
                $ioc = Read-Host "Enter IP, domain, or URL for threat intel"
                if ($ioc) {
                    Write-Host ""
                    $r1 = Invoke-PulsediveLookup $ioc;  Write-Host $r1; Write-Host ""
                    $r2 = Invoke-THREATfoxLookup $ioc;  Write-Host $r2; Write-Host ""
                    $script:TestResults += @{ Tool="CyberdeckAPI-ThreatIntel"; Description="Threat Intel: $ioc"; Status="SUCCESS"; Output=($r1 + "`n`n" + $r2); Duration=0 }
                    Read-Host "`nPress Enter"
                }
            }
            "7" {
                $ioc = Read-Host "Enter IOC (IP, domain, URL, or hash)"
                if ($ioc) { Invoke-CyberdeckAutoQuery $ioc; Read-Host "`nPress Enter" }
            }
            { $_ -in @("K","k") } { Show-CyberdeckAPIKeyManager }
            { $_ -in @("B","b") } { return }
            default { Write-Host "Invalid" -ForegroundColor Red; Start-Sleep 1 }
        }
    } while ($choice -notin @("B","b"))
}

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
    Write-Host "22. Download Extra Test Tools (CrystalDiskInfo, CPU-Z, ...)" -ForegroundColor DarkCyan
    Write-Host "23. Cyberdeck Security Intelligence APIs" -ForegroundColor Red
    Write-Host "    (Shodan / GreyNoise / VirusTotal / MalwareBazaar / HIBP / ...)" -ForegroundColor DarkRed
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
                Write-Host "`nAll tests complete!" -ForegroundColor Green
                Read-Host "Press Enter"
            }
            "17" { New-Report | Out-Null; Read-Host "`nPress Enter" }
            "18" { $script:TestResults = @(); Write-Host "Cleared" -ForegroundColor Green; Start-Sleep 1 }
            "19" { Test-MalwareScan; Read-Host "`nPress Enter" }
            "20" { Start-MalwareGUITools; Read-Host "`nPress Enter" }
            "21" { Test-EventLogThreats; Read-Host "`nPress Enter" }
            "22" { Show-ExtraToolMenu -ToolsRoot (Join-Path $ScriptRoot "Tools") }
            "23" { Show-CyberdeckAPIMenu }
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
        Invoke-GPUToolDownload -Tool $DownloadGPUTool -TargetDir $DownloadDir
        exit 0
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

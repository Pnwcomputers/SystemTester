@echo off
setlocal enableextensions enabledelayedexpansion

:: =====================================================
:: Portable Sysinternals System Tester Launcher
:: Created by Pacific Northwest Computers - 2025
:: Production Ready Version - v3
:: =====================================================

:: Constants
set "MIN_ZIP_SIZE=10000000"
set "DOWNLOAD_TIMEOUT_SEC=180"
set "SCRIPT_VERSION=3.3"
set "_EMPTY_INPUT=0"
set "_NO_INPUT="
if not defined ST_DEBUG set "ST_DEBUG=0"
set "LAUNCH_LOG=%TEMP%\SystemTester_launcher.log"

:: =====================================================
:: Reliable admin detection and elevation
:: =====================================================
set "_ELEV_FLAG=%~1"
set "_DEBUG_FLAG=%~2"
if /i "%_DEBUG_FLAG%"=="debug" set "ST_DEBUG=1"

:: Primary admin check via PowerShell identity (works without Server service)
set "IS_ADMIN="
for /f "usebackq delims=" %%A in (`powershell -NoProfile -Command "(New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)" 2^>nul`) do set "IS_ADMIN=%%A"
if /i "%IS_ADMIN%"=="True" goto :ADMIN_CONFIRMED

:: Fallback check using FLTMC (requires elevation)
fltmc >nul 2>&1 && goto :ADMIN_CONFIRMED

:: Not admin - check if this is retry after elevation attempt
if /i "%_ELEV_FLAG%"=="/elevated" (
    echo.
    echo [WARNING] Admin status could not be verified after elevation.
    echo           Continuing anyway; some tests may be limited.
    echo.
    goto :ADMIN_CONFIRMED
)

:: Request elevation
echo.
echo ========================================================
echo   Administrative privileges required for full testing
echo ========================================================
echo.
echo Some tests require administrator rights:
echo   - DISM and SFC integrity checks
echo   - Energy/battery report generation
echo   - Hardware SMART data access
echo   - System file verification
echo.
echo Requesting elevation...
echo.

set "_ELEV_ARGS=/elevated"
if "%ST_DEBUG%"=="1" set "_ELEV_ARGS=/elevated debug"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -ArgumentList '%_ELEV_ARGS%' -Verb RunAs -WorkingDirectory '%~dp0'"
if errorlevel 1 (
    echo [ERROR] Failed to elevate.
    pause
)
exit /b

:ADMIN_CONFIRMED
title Portable Sysinternals System Tester v%SCRIPT_VERSION%
color 0B

:: Change to script directory
cd /d "%~dp0" 2>nul
if errorlevel 1 (
    echo [ERROR] Cannot access directory: %~dp0
    pause
    exit /b 1
)

echo ========================================================
echo   PORTABLE SYSINTERNALS SYSTEM TESTER v%SCRIPT_VERSION%
echo ========================================================
echo.

:: Set paths
set "SCRIPT_DIR=%cd%"
set "DRIVE_LETTER=%~d0"

:: Locate PowerShell script
set "SCRIPT_PS1=%SCRIPT_DIR%\SystemTester.ps1"
set "SCRIPT_PS1_NAME=SystemTester.ps1"

:: Check path length
for /f %%i in ('powershell -NoProfile -Command "('%SCRIPT_DIR%').Length" 2^>nul') do set "PATH_LENGTH=%%i"
if "%PATH_LENGTH%"=="" set "PATH_LENGTH=0"
if %PATH_LENGTH% GTR 200 (
    echo [WARNING] Path is %PATH_LENGTH% chars. Move to shorter path if errors occur.
    timeout /t 2 >nul
)

echo Running from: %DRIVE_LETTER%
echo Script directory: %SCRIPT_DIR%
echo Path length: %PATH_LENGTH% characters
echo.

:: Verify PowerShell script exists
if not exist "%SCRIPT_PS1%" (
    echo [ERROR] PowerShell script not found: %SCRIPT_PS1%
    echo.
    echo Expected file: SystemTester.ps1
    echo.
    echo Make sure SystemTester.ps1 is in the same folder as this batch file.
    echo.
    pause
    exit /b 1
)

echo Using PowerShell script: %SCRIPT_PS1_NAME%
if "%ST_DEBUG%"=="1" (
    echo [%DATE% %TIME%] Using PS1: "%SCRIPT_PS1%" >> "%LAUNCH_LOG%"
)
echo.

:: Check PowerShell version
echo Checking PowerShell...
for /f "tokens=*" %%v in ('powershell -NoProfile -Command "$PSVersionTable.PSVersion.ToString()" 2^>nul') do set "PS_VERSION=%%v"
if "%PS_VERSION%"=="" (
    echo [ERROR] PowerShell not available or too old.
    echo Requires PowerShell 5.1 or later.
    pause
    exit /b 1
)
echo PowerShell version: %PS_VERSION%
echo.

:: Check for Sysinternals folder
if not exist "%SCRIPT_DIR%\Sysinternals" (
    echo [WARNING] Sysinternals folder not found!
    echo Use Menu Option 5 to download automatically.
    echo.
    timeout /t 2 >nul
)

:MENU
cls
echo ========================================================
echo   PORTABLE SYSINTERNALS SYSTEM TESTER v%SCRIPT_VERSION%
echo ========================================================
echo.
echo Drive: %DRIVE_LETTER% ^| Directory: %SCRIPT_DIR%
echo PowerShell: %PS_VERSION% ^| Admin: YES
echo.
echo --------------------------------------------------------
echo                    MAIN MENU
echo --------------------------------------------------------
echo.
echo 1. Run Interactive Menu (Recommended)
echo 2. Run ALL Tests Automatically
echo 3. Fix PowerShell Execution Policy
echo 4. Verify Tool Integrity (Signatures)
echo 5. Download/Update Sysinternals Suite
echo 6. GPU Testing Tools Manager
echo 7. Extra Test Tools - download / run / update (CrystalDiskInfo, CPU-Z, ...)
echo 8. Help / Troubleshooting
echo 9. Exit
echo.
echo --------------------------------------------------------
call :PROMPT choice "Choose an option (1-9): "
if defined _NO_INPUT goto NO_INPUT

if "!choice!"=="1" goto INTERACTIVE
if "!choice!"=="2" goto AUTORUN
if "!choice!"=="3" goto FIXPOLICY
if "!choice!"=="4" goto VERIFY
if "!choice!"=="5" goto DOWNLOAD
if "!choice!"=="6" goto GPU_TOOLS
if "!choice!"=="7" goto EXTRA_TOOLS
if "!choice!"=="8" goto HELP
if "!choice!"=="9" goto EXIT

echo Invalid choice. Try again.
timeout /t 1 >nul
goto MENU

:INTERACTIVE
echo.
echo ========================================================
echo              STARTING INTERACTIVE MODE
echo ========================================================
echo.
pause
set "PS_EXTRA="
if "%ST_DEBUG%"=="1" set "PS_EXTRA=-NoExit"
powershell.exe -NoProfile -ExecutionPolicy Bypass %PS_EXTRA% -File "%SCRIPT_PS1%"
echo.
if errorlevel 1 (
    echo [ERROR] Script failed (code: %errorlevel%)
    pause
) else (
    echo Completed successfully.
    timeout /t 2 >nul
)
goto MENU

:AUTORUN
echo.
echo ========================================================
echo           RUNNING ALL TESTS AUTOMATICALLY
echo ========================================================
echo.
echo This will run all test suites and generate reports.
echo Includes the Malware/Threat Scan (VirusTotal hash lookups when online).
echo May take 10-30 minutes depending on your system.
echo.
pause
echo.
set "PS_EXTRA="
if "%ST_DEBUG%"=="1" set "PS_EXTRA=-NoExit"
powershell.exe -NoProfile -ExecutionPolicy Bypass %PS_EXTRA% -File "%SCRIPT_PS1%" -AutoRun
set "AUTO_EXIT=!ERRORLEVEL!"
echo.
if "!AUTO_EXIT!"=="0" (
    echo Run complete. Review findings and skipped checks in Reports.
    pause
) else if "!AUTO_EXIT!"=="2" (
    echo [WARNING] Reports saved; one or more checks failed. Review the detailed report.
    pause
) else if "!AUTO_EXIT!"=="3" (
    echo [ERROR] No report bundle saved. Check free space and write access to Reports.
    pause
) else (
    echo [ERROR] System Tester could not complete startup or the run ^(exit !AUTO_EXIT!^).
    pause
)
goto MENU

:FIXPOLICY
echo.
echo ========================================================
echo          FIXING POWERSHELL EXECUTION POLICY
echo ========================================================
echo.
echo Current policy:
powershell -NoProfile -Command "Get-ExecutionPolicy -List | Format-Table -AutoSize"
echo.
echo Setting to RemoteSigned for CurrentUser...
powershell -NoProfile -Command "Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Force; Write-Host 'SUCCESS' -ForegroundColor Green"
echo.
pause
goto MENU

:VERIFY
echo.
echo ========================================================
echo       TOOL INTEGRITY VERIFICATION
echo ========================================================
echo.
echo This will check digital signatures and file sizes
echo of all Sysinternals tools in your installation.
echo.
pause
echo.
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { . ""%SCRIPT_PS1%""; Test-ToolVerification } catch { Write-Error $_; exit 1 }"
echo.
echo Verification complete. Review output above.
echo If issues were found, use Menu Option 5 to re-download.
echo.
pause
goto MENU

:DOWNLOAD
echo.
echo ========================================================
echo      DOWNLOAD/UPDATE SYSINTERNALS SUITE
echo ========================================================
echo.
set "SYSINT_DIR=%SCRIPT_DIR%\Sysinternals"
set "ZIP_FILE=%SCRIPT_DIR%\SysinternalsSuite.zip"
set "DOWNLOAD_URL=https://download.sysinternals.com/files/SysinternalsSuite.zip"

echo This will download ~170MB from Microsoft.
echo Target: %SYSINT_DIR%
echo.
set "confirm="
set /p "confirm=Proceed? (Y/N): "
if /i not "!confirm!"=="Y" goto MENU

echo.
echo Downloading...
:: ============================================================================
:: FIX v2.5: Root cause of v2.4 breakage (reported 2026-04-28):
::   The line "[Net.ServicePointManager]::SecurityProtocol = [Net...]::Tls12"
::   ASSIGNED (=) the protocol enum, which silently DROPPED TLS 1.3 from the
::   set of negotiated protocols. Microsoft's continued TLS 1.2 deprecation
::   work through Q1 2026 (Azure Storage TLS 1.2-min Feb 2026, ongoing CDN
::   hardening) plus the Akamai endpoint behind download.sysinternals.com
::   appears to have started preferring/requiring TLS 1.3 handshakes,
::   producing "underlying connection was closed" errors that get reported
::   to the user as a generic "check your internet" message.
::
:: Changes:
::   1. Use -bor (bitwise OR) to ADD TLS 1.2/1.3 to whatever's already
::      enabled instead of replacing the whole protocol mask.
::   2. Try BITS first (Start-BitsTransfer) - HTTP/2 capable, resumable,
::      uses the BITS service which handles modern protocols cleanly.
::   3. Fall back to Invoke-WebRequest (matches v2.4 behavior).
::   4. Final fallback: System.Net.WebClient with cert validation bypass
::      for VPN/proxy TLS-inspection environments (Mullvad, Tailscale).
::   5. Save and restore both SecurityProtocol and the cert callback so
::      the script doesn't leave the PowerShell session in a weakened state.
::   6. Each method reports specifically which one failed and which one
::      worked, so future debugging is not a guessing game.
:: ============================================================================
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
    "$ProgressPreference='SilentlyContinue';" ^
    "$url='%DOWNLOAD_URL%';" ^
    "$out='%ZIP_FILE%';" ^
    "$timeout=%DOWNLOAD_TIMEOUT_SEC%;" ^
    "$origCallback=[Net.ServicePointManager]::ServerCertificateValidationCallback;" ^
    "$origProtocol=[Net.ServicePointManager]::SecurityProtocol;" ^
    "try {" ^
    "  $proto=[Net.ServicePointManager]::SecurityProtocol;" ^
    "  try { $proto = $proto -bor [Net.SecurityProtocolType]::Tls12 } catch {};" ^
    "  try { $proto = $proto -bor [Net.SecurityProtocolType]::Tls13 } catch {};" ^
    "  [Net.ServicePointManager]::SecurityProtocol = $proto;" ^
    "  $ok=$false; $lastErr='(none)';" ^
    "  if (-not $ok) {" ^
    "    try {" ^
    "      Import-Module BitsTransfer -ErrorAction Stop;" ^
    "      Start-BitsTransfer -Source $url -Destination $out -ErrorAction Stop;" ^
    "      if (Test-Path $out) { $ok=$true; Write-Host '  [Method: BITS]' -ForegroundColor DarkGray }" ^
    "    } catch { $lastErr=$_.Exception.Message; Write-Host ('  BITS failed: ' + $lastErr) -ForegroundColor DarkYellow }" ^
    "  }" ^
    "  if (-not $ok) {" ^
    "    try {" ^
    "      $p=@{ Uri=$url; OutFile=$out; UseBasicParsing=$true; TimeoutSec=$timeout };" ^
    "      Invoke-WebRequest @p -ErrorAction Stop;" ^
    "      if (Test-Path $out) { $ok=$true; Write-Host '  [Method: Invoke-WebRequest]' -ForegroundColor DarkGray }" ^
    "    } catch { $lastErr=$_.Exception.Message; Write-Host ('  Invoke-WebRequest failed: ' + $lastErr) -ForegroundColor DarkYellow }" ^
    "  }" ^
    "  if (-not $ok) {" ^
    "    try {" ^
    "      [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true };" ^
    "      $wc=New-Object System.Net.WebClient;" ^
    "      $wc.Headers.Add('User-Agent','Mozilla/5.0 SystemTester/2.5');" ^
    "      $wc.DownloadFile($url,$out);" ^
    "      $wc.Dispose();" ^
    "      if (Test-Path $out) { $ok=$true; Write-Host '  [Method: WebClient + cert bypass]' -ForegroundColor DarkGray }" ^
    "    } catch { $lastErr=$_.Exception.Message; Write-Host ('  WebClient failed: ' + $lastErr) -ForegroundColor DarkYellow }" ^
    "  }" ^
    "  if ($ok) {" ^
    "    Write-Host 'Download complete' -ForegroundColor Green" ^
    "  } else {" ^
    "    Write-Host ('ERROR: All download methods failed. Last error: ' + $lastErr) -ForegroundColor Red;" ^
    "    exit 1" ^
    "  }" ^
    "} finally {" ^
    "  [Net.ServicePointManager]::ServerCertificateValidationCallback = $origCallback;" ^
    "  [Net.ServicePointManager]::SecurityProtocol = $origProtocol;" ^
    "}"

if errorlevel 1 (
    echo.
    echo Download failed via all methods ^(BITS, Invoke-WebRequest, WebClient^).
    echo If you are on a VPN with TLS inspection, try disconnecting it and retrying.
    echo Manual fallback: %DOWNLOAD_URL%
    echo                  Extract to: %SYSINT_DIR%
    if exist "%ZIP_FILE%" del "%ZIP_FILE%" 2>nul
    pause
    goto MENU
)

if not exist "%ZIP_FILE%" (
    echo [ERROR] Download failed - file not created
    pause
    goto MENU
)

for %%A in ("%ZIP_FILE%") do set "FILE_SIZE=%%~zA"
if %FILE_SIZE% LSS %MIN_ZIP_SIZE% (
    echo [ERROR] File too small (%FILE_SIZE% bytes^)
    del "%ZIP_FILE%" 2>nul
    pause
    goto MENU
)

echo File downloaded: %FILE_SIZE% bytes
echo.
echo Extracting...
if not exist "%SYSINT_DIR%" mkdir "%SYSINT_DIR%"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Expand-Archive -Path '%ZIP_FILE%' -DestinationPath '%SYSINT_DIR%' -Force; Write-Host 'Extracted successfully' -ForegroundColor Green"

if errorlevel 1 (
    echo [ERROR] Extraction failed. Remove any partial files and retry.
    if exist "%ZIP_FILE%" del "%ZIP_FILE%" 2>nul
    pause
    goto MENU
)

del "%ZIP_FILE%" 2>nul
echo.
set "TOOL_COUNT=0"
for %%F in ("%SYSINT_DIR%\*.exe") do set /a TOOL_COUNT+=1
echo [SUCCESS] %TOOL_COUNT% tools installed in %SYSINT_DIR%
echo.
echo TIP: Use Menu Option 4 to verify tool integrity
echo.
pause
goto MENU

:EXTRA_TOOLS
:: Extra Test Tools (v3.3: download, run, verify, update check). All logic
:: lives in the PS1 (Invoke-ExtraToolDownload) so no PowerShell code has to survive cmd.exe
:: escaping. Tools land in %SCRIPT_DIR%\Tools\<ToolName>\ as portable builds.
cls
echo ========================================================
echo        EXTRA TEST TOOLS - DOWNLOAD / RUN
echo ========================================================
echo.
echo Downloads portable builds of third-party test tools from
echo their official sources into: %SCRIPT_DIR%\Tools\
echo Each download is size-checked, SHA-256 verified where the
echo publisher provides a hash, and signature-checked.
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PS1%" -DownloadTool "Menu" -DownloadDir "%SCRIPT_DIR%\Tools"
if errorlevel 1 (
    echo.
    echo [ERROR] Extra Test Tools manager exited with an error.
    pause
)
goto MENU

:GPU_TOOLS
cls
echo ========================================================
echo          GPU TESTING TOOLS MANAGER
echo ========================================================
echo.
set "GPU_TOOLS_DIR=%SCRIPT_DIR%\Tools"
set "GPUZ_PATH=%GPU_TOOLS_DIR%\GPU-Z.exe"
set "GPUZ_URL=https://www.techpowerup.com/gpuz/"
set "GPUZ_SIZE="

echo GPU Tools Directory: %GPU_TOOLS_DIR%
echo.
echo --------------------------------------------------------
echo AVAILABLE GPU TESTING TOOLS:
echo --------------------------------------------------------
echo.
echo 1. GPU-Z (TechPowerUp) - Detailed GPU monitoring
echo 2. Check NVIDIA Drivers/Tools
echo 3. Check AMD Drivers/Tools
echo 4. Download Recommendations (URLs)
echo 5. Download GPU Tools Automatically
echo 6. Return to Main Menu
echo.
echo --------------------------------------------------------
echo INSTALLED TOOLS:
echo --------------------------------------------------------
if exist "%GPUZ_PATH%" (
    for %%A in ("%GPUZ_PATH%") do set "GPUZ_SIZE=%%~zA"
    if not defined GPUZ_SIZE set "GPUZ_SIZE=0"
    if !GPUZ_SIZE! LSS 500000 (
        echo [!] GPU-Z.exe - File appears incomplete (!GPUZ_SIZE! bytes)
    ) else (
        echo [OK] GPU-Z.exe - Installed (!GPUZ_SIZE! bytes)
    )
) else (
    echo [ ] GPU-Z.exe - Not installed
)

if exist "C:\Program Files\NVIDIA Corporation\NVSMI\nvidia-smi.exe" (
    echo [OK] NVIDIA System Management Interface
) else (
    echo [ ] NVIDIA-SMI - Not installed ^(NVIDIA GPU drivers^)
)

:: Check for AMD tools
set "AMD_COUNT="
for /f %%A in ('powershell -NoProfile -Command "(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' } | ForEach-Object { Get-ItemProperty $_.PsPath -ErrorAction SilentlyContinue } | Where-Object { $_.DriverDesc -match 'AMD|Radeon' }).Count" 2^>nul') do set "AMD_COUNT=%%A"
if not defined AMD_COUNT set "AMD_COUNT=0"
if not "!AMD_COUNT!"=="0" (
    echo [OK] AMD GPU Drivers - Detected (!AMD_COUNT! device^(s^))
) else (
    echo [ ] AMD GPU Drivers - Not detected
)

echo.
call :PROMPT gpu_choice "Choose an option (1-6): "
if defined _NO_INPUT goto NO_INPUT

if "!gpu_choice!"=="1" goto GPU_TOOLS_GPUZ
if "!gpu_choice!"=="2" goto GPU_TOOLS_NVIDIA
if "!gpu_choice!"=="3" goto GPU_TOOLS_AMD
if "!gpu_choice!"=="4" goto GPU_TOOLS_RECOMMEND
if "!gpu_choice!"=="5" goto GPU_TOOLS_DOWNLOAD
if "!gpu_choice!"=="6" goto MENU

echo Invalid choice.
timeout /t 1 >nul
goto GPU_TOOLS

:GPU_TOOLS_GPUZ
cls
echo ========================================================
echo              GPU-Z INSTALLATION
echo ========================================================
echo.

if exist "%GPUZ_PATH%" (
    echo GPU-Z is already installed at:
    echo %GPUZ_PATH%
    echo.
    set "GPUZ_SIZE="
    for %%A in ("%GPUZ_PATH%") do set "GPUZ_SIZE=%%~zA"
    if not defined GPUZ_SIZE set "GPUZ_SIZE=0"
    echo Size: !GPUZ_SIZE! bytes
    if !GPUZ_SIZE! LSS 500000 (
        echo WARNING: File size is unusually small. Re-download recommended.
        echo.
    )
    echo.
    set "run_gpuz="
    set /p "run_gpuz=Run GPU-Z now? (Y/N): "
    if /i "!run_gpuz!"=="Y" (
        echo.
        echo Launching GPU-Z...
        start "" "%GPUZ_PATH%"
        timeout /t 2 >nul
    )
    goto GPU_TOOLS
)

echo GPU-Z is FREE software from TechPowerUp.
echo.
echo DOWNLOAD INSTRUCTIONS:
echo ----------------------
echo 1. Visit: %GPUZ_URL%
echo 2. Click "Download" button
echo 3. Save the file
echo 4. IMPORTANT: Save it as: %GPUZ_PATH%
echo.
echo Creating Tools directory...
if not exist "%GPU_TOOLS_DIR%" (
    mkdir "%GPU_TOOLS_DIR%" 2>nul
    if errorlevel 1 (
        echo [ERROR] Cannot create directory: %GPU_TOOLS_DIR%
        pause
        goto GPU_TOOLS
    )
    echo [OK] Directory created
)

echo.
echo Opening download page in browser...
start "" "%GPUZ_URL%"
echo.
echo ========================================================
echo MANUAL INSTALLATION STEPS:
echo ========================================================
echo.
echo 1. Download GPU-Z from the webpage that just opened
echo 2. Save it to: %GPU_TOOLS_DIR%
echo 3. Rename it to: GPU-Z.exe
echo.
echo Full path should be: %GPUZ_PATH%
echo.
echo NOTE: TechPowerUp doesn't provide direct download links,
echo       so manual download is required.
echo.
pause
goto GPU_TOOLS

:GPU_TOOLS_NVIDIA
cls
echo ========================================================
echo           NVIDIA TOOLS VERIFICATION
echo ========================================================
echo.

set "NVIDIA_SMI=C:\Program Files\NVIDIA Corporation\NVSMI\nvidia-smi.exe"
set "NVIDIA_DRIVERS=C:\Program Files\NVIDIA Corporation"

if exist "%NVIDIA_SMI%" (
    echo [OK] NVIDIA System Management Interface found
    echo.
    echo Running nvidia-smi...
    echo ========================================================
    "%NVIDIA_SMI%" --query-gpu=name,driver_version,memory.total --format=csv
    echo ========================================================
    echo.
    echo Full nvidia-smi output:
    "%NVIDIA_SMI%"
) else (
    echo [!] NVIDIA-SMI not found
    echo.
    echo This tool is included with NVIDIA GPU drivers.
    echo.
    echo If you have an NVIDIA GPU but nvidia-smi is missing:
    echo 1. Update your NVIDIA drivers from:
    echo    https://www.nvidia.com/Download/index.aspx
    echo 2. Or use GeForce Experience ^(for gaming GPUs^)
    echo.
    echo If you don't have an NVIDIA GPU, this is normal.
)

echo.
echo --------------------------------------------------------
echo OTHER NVIDIA TOOLS:
echo --------------------------------------------------------
echo.
echo - NVIDIA Control Panel (included with drivers)
echo - GeForce Experience (for gaming GPUs)
echo - NVIDIA Inspector (advanced overclocking)
echo.
pause
goto GPU_TOOLS

:GPU_TOOLS_AMD
cls
echo ========================================================
echo             AMD TOOLS VERIFICATION
echo ========================================================
echo.

:: Check for AMD GPU
set "AMD_COUNT="
for /f %%A in ('powershell -NoProfile -Command "(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' } | ForEach-Object { Get-ItemProperty $_.PsPath -ErrorAction SilentlyContinue } | Where-Object { $_.DriverDesc -match 'AMD|Radeon' }).Count" 2^>nul') do set "AMD_COUNT=%%A"
if not defined AMD_COUNT set "AMD_COUNT=0"

if not "!AMD_COUNT!"=="0" (
    echo [OK] AMD GPU Detected: !AMD_COUNT! device^(s^)
    echo.
    echo AMD Driver Information:
    echo ========================================================
    powershell -NoProfile -Command "Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' } | ForEach-Object { $info = Get-ItemProperty $_.PsPath -ErrorAction SilentlyContinue; if ($info.DriverDesc -match 'AMD|Radeon') { '{0}: {1}' -f $_.PSChildName,$info.DriverDesc; if ($info.DriverVersion) { '  Driver Version: {0}' -f $info.DriverVersion }; if ($info.DriverDate) { '  Driver Date: {0}' -f $info.DriverDate }; '' } }"
    echo ========================================================
    echo.
    echo NOTE: AMD doesn't provide a command-line tool like
    echo       nvidia-smi by default.
    echo.
    echo AMD Tools available:
    echo - AMD Radeon Software (included with drivers)
    echo - AMD Cleanup Utility (for driver issues)
    echo.
    echo Update drivers from:
    echo https://www.amd.com/en/support
) else (
    echo [!] AMD GPU not detected
    echo.
    echo If you have an AMD GPU but it's not detected:
    echo 1. Update AMD drivers from: https://www.amd.com/en/support
    echo 2. Use AMD Auto-Detect tool
    echo.
    echo If you don't have an AMD GPU, this is normal.
)

echo.
pause
goto GPU_TOOLS

:GPU_TOOLS_RECOMMEND
cls
echo ========================================================
echo        RECOMMENDED GPU TESTING TOOLS
echo ========================================================
echo.
echo --------------------------------------------------------
echo MONITORING ^& DIAGNOSTICS:
echo --------------------------------------------------------
echo.
echo 1. GPU-Z (TechPowerUp)
echo    - Real-time monitoring
echo    - Sensor logging
echo    - BIOS extraction
echo    URL: https://www.techpowerup.com/gpuz/
echo.
echo 2. HWiNFO64
echo    - Comprehensive system monitoring
echo    - GPU sensors included
echo    URL: https://www.hwinfo.com/
echo.
echo 3. MSI Afterburner
echo    - Overclocking
echo    - Real-time monitoring
echo    - On-screen display
echo    URL: https://www.msi.com/Landing/afterburner
echo.
echo --------------------------------------------------------
echo STRESS TESTING:
echo --------------------------------------------------------
echo.
echo 4. FurMark (Geeks3D)
echo    - GPU stress test
echo    - WARNING: Generates significant heat!
echo    - Use carefully on laptops
echo    URL: https://geeks3d.com/furmark/
echo.
echo 5. Unigine Heaven/Valley/Superposition
echo    - Benchmark ^& stress test
echo    - Beautiful graphics
echo    URL: https://benchmark.unigine.com/
echo.
echo 6. OCCT (GPU Test)
echo    - Error detection
echo    - Stability testing
echo    URL: https://www.ocbase.com/
echo.
echo --------------------------------------------------------
echo BENCHMARKING:
echo --------------------------------------------------------
echo.
echo 7. 3DMark (UL Solutions)
echo    - Industry standard benchmark
echo    - Free basic version available
echo    URL: https://benchmarks.ul.com/3dmark
echo.
echo 8. UserBenchmark
echo    - Quick comparative benchmark
echo    - Free
echo    URL: https://www.userbenchmark.com/
echo.
echo --------------------------------------------------------
echo IMPORTANT WARNINGS:
echo --------------------------------------------------------
echo.
echo - Stress tests generate SIGNIFICANT HEAT
echo - Monitor temperatures during tests
echo - Ensure adequate cooling
echo - Stop if temps exceed 85C (GPU) / 95C (hotspot)
echo - Laptop users: Use caution with stress tests
echo.
echo ========================================================
echo.
pause
goto GPU_TOOLS

:GPU_TOOLS_DOWNLOAD
cls
echo ========================================================
echo          GPU TOOLS - AUTO DOWNLOAD MANAGER
echo ========================================================
echo.
echo Tools Directory: %GPU_TOOLS_DIR%
echo.

:: Ensure Tools directory exists
if not exist "%GPU_TOOLS_DIR%" (
    mkdir "%GPU_TOOLS_DIR%" 2>nul
    if errorlevel 1 (
        echo [ERROR] Cannot create Tools directory: %GPU_TOOLS_DIR%
        pause
        goto GPU_TOOLS
    )
)

echo TOOL STATUS:
echo --------------------------------------------------------
:: GPU-Z
if exist "%GPU_TOOLS_DIR%\GPU-Z.exe" (
    for %%A in ("%GPU_TOOLS_DIR%\GPU-Z.exe") do (
        if %%~zA LSS 500000 (echo [!] GPU-Z.exe - Incomplete ^(%%~zA bytes^)) else (echo [OK] GPU-Z.exe - Installed ^(%%~zA bytes^))
    )
) else (echo [ ] GPU-Z.exe          - Not installed)

:: HWiNFO64
if exist "%GPU_TOOLS_DIR%\HWiNFO64.exe" (
    for %%A in ("%GPU_TOOLS_DIR%\HWiNFO64.exe") do echo [OK] HWiNFO64.exe       - Installed ^(%%~zA bytes^)
) else (echo [ ] HWiNFO64.exe       - Not installed)

:: MSI Afterburner
if exist "%GPU_TOOLS_DIR%\MSIAfterburnerSetup.zip" (
    for %%A in ("%GPU_TOOLS_DIR%\MSIAfterburnerSetup.zip") do echo [OK] MSI Afterburner     - Downloaded ^(%%~zA bytes^)
) else (echo [ ] MSI Afterburner     - Not downloaded)

:: FurMark
if exist "%GPU_TOOLS_DIR%\FurMark_Setup.exe" (
    for %%A in ("%GPU_TOOLS_DIR%\FurMark_Setup.exe") do echo [OK] FurMark_Setup.exe  - Installed ^(%%~zA bytes^)
) else (echo [ ] FurMark_Setup.exe  - Not installed)

echo.
echo --------------------------------------------------------
echo DOWNLOAD OPTIONS:
echo --------------------------------------------------------
echo.
echo 1. GPU-Z         - Open browser (site requires manual download)
echo 2. HWiNFO64      - Open browser (site requires manual download)
echo 3. MSI Afterburner - Auto-download from MSI servers
echo 4. FurMark         - Auto-download from Geeks3D
echo 5. Open all browser downloads at once
echo 6. Back to GPU Tools Menu
echo.
echo Note: Auto-download tries curl.exe, BITS, then Invoke-WebRequest.
echo --------------------------------------------------------
echo.
call :PROMPT dl_choice "Choose (1-6): "
if defined _NO_INPUT goto NO_INPUT

if "!dl_choice!"=="1" goto GPU_DL_GPUZ_BROWSER
if "!dl_choice!"=="2" goto GPU_DL_HWINFO_BROWSER
if "!dl_choice!"=="3" goto GPU_DL_AFTERBURNER
if "!dl_choice!"=="4" goto GPU_DL_FURMARK
if "!dl_choice!"=="5" goto GPU_DL_ALL_BROWSER
if "!dl_choice!"=="6" goto GPU_TOOLS

echo Invalid choice.
timeout /t 1 >nul
goto GPU_TOOLS_DOWNLOAD

:GPU_DL_GPUZ_BROWSER
echo.
echo Opening GPU-Z download page...
start "" "https://www.techpowerup.com/gpuz/"
echo.
echo Save the file as: %GPU_TOOLS_DIR%\GPU-Z.exe
echo.
pause
goto GPU_TOOLS_DOWNLOAD

:GPU_DL_HWINFO_BROWSER
echo.
echo Opening HWiNFO64 download page...
start "" "https://www.hwinfo.com/download/"
echo.
echo Save HWiNFO64.exe to: %GPU_TOOLS_DIR%\HWiNFO64.exe
echo.
pause
goto GPU_TOOLS_DOWNLOAD

:GPU_DL_ALL_BROWSER
echo.
echo Opening all GPU tool download pages...
start "" "https://www.techpowerup.com/gpuz/"
timeout /t 1 >nul
start "" "https://www.hwinfo.com/download/"
timeout /t 1 >nul
start "" "https://www.msi.com/Landing/afterburner"
timeout /t 1 >nul
start "" "https://geeks3d.com/furmark/"
echo.
echo All pages opened. Save tools to: %GPU_TOOLS_DIR%\
echo.
pause
goto GPU_TOOLS_DOWNLOAD

:GPU_DL_AFTERBURNER
echo.
echo ========================================================
echo          DOWNLOADING MSI AFTERBURNER
echo ========================================================
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PS1%" -DownloadGPUTool "MSIAfterburner" -DownloadDir "%GPU_TOOLS_DIR%"
if errorlevel 1 (
    echo.
    echo Auto-download failed. Opening MSI download page instead...
    timeout /t 2 >nul
    start "" "https://www.msi.com/Landing/afterburner"
)
echo.
pause
goto GPU_TOOLS_DOWNLOAD

:GPU_DL_FURMARK
echo.
echo ========================================================
echo            DOWNLOADING FURMARK
echo ========================================================
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PS1%" -DownloadGPUTool "FurMark" -DownloadDir "%GPU_TOOLS_DIR%"
if errorlevel 1 (
    echo.
    echo Auto-download failed. Opening FurMark download page instead...
    timeout /t 2 >nul
    start "" "https://geeks3d.com/furmark/"
)
echo.
pause
goto GPU_TOOLS_DOWNLOAD

:HELP
cls
echo ========================================================
echo         HELP / TROUBLESHOOTING GUIDE v%SCRIPT_VERSION%
echo ========================================================
echo.
echo NEW IN v3.3:
echo   - Extra Test Tools are now part of the test suite: run any downloaded
echo     tool from Option 7 with R^<number^> ^(e.g. R1^), re-verify them with
echo     Option 4, and check for newer versions with U
echo   - Run ALL / AutoRun / PS menu 23 add an extra-tools inventory plus
echo     CrystalDiskInfo SMART health and BlueScreenView crash-dump results
echo     to the report ^(admin; tools must be downloaded first^)
echo   - Browser-only tools ^(CPU-Z, HWiNFO64^) are reported as "page opened"
echo     until you extract them into their Tools folder
echo.
echo PREVIOUS (v3.2):
echo   - Extra Test Tools download manager ^(Main Menu Option 7, also PS
echo     Menu Option 22^): portable CrystalDiskInfo, CrystalDiskMark, CPU-Z,
echo     LibreHardwareMonitor and more, from official sources, into Tools\
echo   - Each download is size-checked, SHA-256 verified where the publisher
echo     provides a hash, and its main EXE signature-checked
echo   - Scripted use: SystemTester.ps1 -DownloadTool All ^(or a tool key^)
echo   - Help moved to Option 8, Exit to Option 9
echo.
echo OLDER (v3.1):
echo   - Threat scan is now self-aware: the Event Log audit no longer flags
echo     its OWN PowerShell script blocks, and Defender detections that fire
echo     on this tool's own content are separated from real external threats
echo     ^(no more false CRITICAL when the only hit is the tool itself^)
echo   - Detection lines now show the flagged file Path for quick triage
echo.
echo PREVIOUS (v3.0):
echo   - Event Log Threat Audit ^(PS Menu Option 21, also runs inside the
echo     Malware/Threat Scan^): Defender detections and tampering, cleared
echo     logs, new-service persistence ^(7045^), security service crashes,
echo     suspicious PowerShell ^(4104^), new accounts / admin-group adds,
echo     failed-logon brute-force detection, Sysmon presence check
echo   - Lookback window: 14 days ^(Defender detections: 30 days^)
echo   - Malware/Threat Scan ^(PS Menu Option 19, also in Run ALL Tests^):
echo     Autoruns scan of every autostart location with signature verification
echo     and VirusTotal hash lookups ^(hashes only - files are never uploaded^)
echo     Running-process checks: unsigned images, temp-path launches,
echo     system-process name masquerading, unsigned loaded DLLs
echo     Findings feed the report RECOMMENDATIONS section automatically
echo   - GUI Threat Analysis launcher ^(PS Menu Option 20^): opens Process
echo     Explorer and/or Autoruns with VirusTotal checking pre-enabled
echo.
echo PREVIOUS (v2.6):
echo   - Fixed speed test: curl.exe ^(WinHTTP/TLS1.3^) now tried first
echo   - Fixed speed test: BITS added as second method before .NET IWR
echo   - Fixed speed test: Hetzner URL replaced ^(DNS no longer resolves^)
echo   - Added GPU Tools Download Manager ^(Menu 6 ^> Option 5^)
echo     Auto-downloads MSI Afterburner and FurMark; browser for GPU-Z/HWiNFO
echo.
echo PREVIOUS (v2.5):
echo   - Fixed Sysinternals download failure (post 2026-04-28)
echo   - Root cause: TLS protocol assignment dropped TLS 1.3 support
echo   - Now uses BITS first, falls back to IWR, then WebClient
echo   - Properly preserves and restores SecurityProtocol state
echo   - Updated download size estimate (~170MB, was ~35MB)
echo   - Increased download timeout to 180s for larger payload
echo.
echo PREVIOUS (v2.4):
echo   - Fixed Test-NetConnection port=0 error (latency test)
echo   - Fixed SSL/TLS download failure under VPN/proxy (Mullvad, Tailscale)
echo   - Multiple fallback URLs for internet speed test
echo   - Fixed PsPing latency parsing (flexible regex)
echo   - Virtual/VPN adapters no longer flagged as slow NICs
echo   - Report files now use ASCII encoding (no more garbled bullets)
echo   - Removed stale legacy script name reference
echo.
echo --------------------------------------------------------
echo COMMON ISSUES:
echo --------------------------------------------------------
echo.
echo 1. EXECUTION POLICY ERRORS
echo    Solution: Use Menu Option 3
echo.
echo 2. SYSINTERNALS TOOLS NOT FOUND
echo    Solution: Use Menu Option 5 to download
echo.
echo 3. TOOLS MAY BE CORRUPTED
echo    Solution: Use Menu Option 4 to verify integrity
echo              Then Option 5 to re-download if needed
echo.
echo 4. DOWNLOAD FAILS (SSL/TLS / connection closed)
echo    Cause: Forced TLS 1.2-only (v2.4) dropped TLS 1.3 support after
echo    Microsoft/Akamai endpoint hardening around April 2026.
echo    v2.5 fix: tries BITS, then Invoke-WebRequest, then WebClient,
echo    with TLS 1.2 + 1.3 negotiated additively.
echo    Manual fallback:
echo    https://download.sysinternals.com/files/SysinternalsSuite.zip
echo    Extract to: %SCRIPT_DIR%\Sysinternals\
echo.
echo 5. NETWORK SPEED TEST FAILS
echo    Cause: TLS 1.3 endpoint + .NET WebRequest incompatibility, or VPN.
echo    v2.6 fix: tries curl.exe ^(WinHTTP/TLS1.3^) first, then BITS, then .NET IWR.
echo    Hetzner URL replaced with Tele2 ^(Hetzner hostname no longer resolves^).
echo    If still failing: disconnect VPN and retry, or check firewall/proxy.
echo.
echo 6. TESTS TAKE TOO LONG
echo    Expected durations:
echo    - CPU Test: 10 seconds
echo    - Energy Report: 15 seconds
echo    - Windows Update: 30-90 seconds
echo    - DISM/SFC: 5-15 minutes each
echo.
echo 7. REPORTS NOT GENERATED
echo    - Check write permissions
echo    - Ensure tests completed
echo    - Look for SystemTest_Clean_*.txt
echo.
echo 8. PATH TOO LONG
echo    Current: %PATH_LENGTH% characters
echo    Limit: 260 characters
echo    Solution: Move to C:\SysTest\
echo.
echo --------------------------------------------------------
echo FEATURES:
echo --------------------------------------------------------
echo.
echo REPORT TYPES:
echo   Clean Report - Summary with key findings
echo   Detailed Report - Full output from all tests
echo.
echo TOOL VERIFICATION:
echo   Checks digital signatures of all tools
echo   Validates file sizes
echo   Identifies Microsoft-signed vs others
echo.
echo GPU TESTING:
echo   Enhanced multi-GPU support
echo   NVIDIA-SMI integration
echo   AMD driver detection
echo   GPU Tools Download Manager ^(Option 6 ^> Option 5^)
echo     - MSI Afterburner: auto-download ^(curl/BITS/IWR^)
echo     - FurMark: auto-download ^(curl/BITS/IWR^)
echo     - GPU-Z, HWiNFO64: browser download ^(site restrictions^)
echo.
echo ADMIN DETECTION:
echo   Auto-elevates on startup
echo   Skips admin-required tests when not elevated
echo   Shows clear warnings about limitations
echo.
echo SUPPORT:
echo   https://docs.microsoft.com/sysinternals
echo.
pause
goto MENU

:EXIT
echo.
echo ========================================================
echo Thank you for using PNW Computers' Portable Sysinternals System Tester!
echo                    Version %SCRIPT_VERSION%
echo ========================================================
echo.
echo Reports saved in: %SCRIPT_DIR%\Reports\
echo   - SystemTest_Clean_*.txt (summary)
echo   - SystemTest_Detailed_*.txt (full output)
echo   - energy-report.html (if power test ran)
echo.
pause
exit /b 0

:: =====================================================
:: Shared menu prompt:  call :PROMPT <varname> "<prompt text>"
:: Clears the variable first (so Enter doesn't repeat the last
:: choice) and sets _NO_INPUT after 5 empty answers in a row, so
:: non-interactive runs (CI, RMM tools) exit instead of looping.
:: =====================================================
:PROMPT
set "%~1="
set /p "%~1=%~2"
if defined %~1 (
    set "_EMPTY_INPUT=0"
) else (
    set /a "_EMPTY_INPUT+=1"
    if !_EMPTY_INPUT! GEQ 5 set "_NO_INPUT=1"
)
exit /b 0

:NO_INPUT
echo.
echo ========================================================
echo   No input received after several prompts - exiting.
echo   The launcher needs someone at the keyboard to pick
echo   menu options. For unattended runs, start the
echo   PowerShell script directly instead.
echo ========================================================
echo.
pause
exit /b 1

# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

### Added
- Optional read-only comparison of two saved Full Windows schema-v1 JSON reports: exact check identities, status/native exit changes and explicit one-sided coverage. Rejects ambiguous repeated checks and incompatible reports; no live diagnostics.

### 🔧 Changed
- **Every download checks the server's certificate**, with no exceptions: the Sysinternals Suite, MSI Afterburner, FurMark and the network speed test now do what the Extra Test Tools already did. On a network that inspects web traffic with a certificate Windows doesn't trust, they fail, keep nothing and say to use another network or download by hand from the vendor page. The speed test says why it couldn't measure. The last WebClient fallback of the Sysinternals download is gone.
- **Downloads are checked before use:** the Sysinternals download (Option 5) installs only programs with a valid Microsoft signature and names any it leaves out. MSI Afterburner and FurMark must have a valid signature, and the signer's name is shown; a file without one is deleted and the vendor page is given.
- **Verify Tool Integrity** (Option 4) ends with what it found, for example "15 of 16 tools have a valid Microsoft signature; 1 not signed". Unsigned tools and tools from another publisher now count as something to act on.
- `tests/downloads.Tests.ps1` checks certificates against a local server with an untrusted certificate, and fails if a certificate check is switched off in any script.
- **LibreHardwareMonitor note** (shown before download and launch) and the README now explain its PawnIO prompt: OK installs the PawnIO kernel driver, which stays on the machine after the tool closes; Cancel still opens the tool with fewer CPU and motherboard sensors.
- **README** follows DeployWorkstation's layout: version tables, emoji section headings, Roadmap, Contributing, License, Support & Contact and Statistics sections.

### 🔧 Fixed
- **Launcher:** the GPU Tools menu no longer shows GPU-Z and AMD drivers as both installed and missing, a failed interactive run no longer also prints "Completed successfully.", and the AMD page no longer runs its "found" and "not found" text together. The batch file check now fails on this kind of mistake.

### 🔧 Project
- `ROADMAP.md` and `TODO.md` hold the plan and the next steps. The planned items listed here and in the README moved there.
- The PowerShell lint fails on error-level findings instead of only listing them. Pull requests now get the `build`, `test` and `lint` checks that the branch rules ask for, and editing `Compare-SystemTesterReports.ps1` runs the report tests.

---

## [3.3] - 2026-12-15

### 🚀 Added
- **Extra Test Tools are part of the suite**, not only a download manager:
  - **Run from the menu:** launcher Option 7 / PS menu 22 now shows which tools are downloaded (`[OK]`) and runs one with `R<number>`. Every launch re-checks the EXE first and refuses a tool that fails. LibreHardwareMonitor asks for administrator rights (UAC), Prime95 asks before starting.
  - **In Run ALL, `-AutoRun` and new PS menu 23 (Extra Tools Checks):** an inventory with integrity state, CrystalDiskInfo health status per drive via its documented `/CopyExit` mode, and BlueScreenView crash-dump count and blamed drivers via `/stext`. Results land in the clean report (EXTRA TEST TOOLS section, plus recommendations for Caution/Bad drives, crash dumps and failed integrity) and the detailed report. Both need administrator rights and are SKIPPED with a note when not downloaded.
  - **Option 4 (Verify Tool Integrity)** now also re-checks downloaded extra tools: main EXE against the SHA-256 recorded at download, and its signature. Also available as `-DownloadTool Verify` and `V` in the menu.
  - **Newer-version check** for the pinned tools: CrystalDiskInfo and CrystalDiskMark against SourceForge's release feed, Prime95 against mersenne.org. Shown before each download, with `U` in the menu and `-DownloadTool Updates`. The pinned, hash-checked version is still what gets downloaded.
  - **Publisher check:** CrystalDiskInfo and CrystalDiskMark must be signed by `CrystalMark Inc.` (read from the signed 9.9.5 and 9.0.3 EXEs); an unsigned EXE or another publisher now fails the install instead of only warning.
  - **BlueScreenView SHA-256** is checked against NirSoft's official hash page instead of only being recorded.
  - `SOURCE.txt` also records the main EXE path and its SHA-256.
- Optional shared toolkit cases for both editions and bundled schema/status helpers; established standalone interfaces and process exits remain.
- Recovery Edition 1.2.0 offline crash and boot evidence: bug check code and parameters decoded from the first 96 bytes of MEMORY.DMP and capped minidumps (64-bit `PAGEDU64` and 32-bit `PAGEDUMP` headers only), a fixed System-log selection of unexpected-shutdown, bug check and disk/NTFS error events, a bounded `SrtTrail.txt` tail, and visibility of pending servicing markers. All are read-only, bounded and report `Partial`/`Unavailable` rather than implying a clean result. No symbol resolution, stack analysis or root-cause verdict.
- Recovery evidence module with bounded file/event/EFS samples, explicit truncation and partial status, fixed-file Windows candidate checks and read-only BitLocker lock/protection/conversion methods.
- Disposable offline/provider fixtures and shared case report regression checks under Windows PowerShell 5.1 and PowerShell 7.
- Optional per-check CSV export (`-ExportCsv`) and configurable artifact location (`-ReportDir`) for local or approved network report storage.

### 🔧 Fixed
- **Browser-only tools (CPU-Z, HWiNFO64)** were counted as "Installed" when only their download page opened. The summary now shows Installed / Download page opened / Failed.
- Direct `-AutoRun` no longer prompts and returns distinct setup, check failure and report-writing outcomes. Native nonzero exits and missing tools are recorded instead of silently reported as successful or omitted.
- Reports keep non-ASCII output, use unique run IDs and stage writes before publication to avoid overwriting earlier evidence and minimize incomplete bundles.

### 🧪 CI
- **Markdown Link Check** (#38): checks every file instead of stopping at the first error, then lists each dead link with its file in the log and the job summary. All links in the repo pass as of this release; the last failure (Dec 10, a WinPE Builder `docs/OPERATIONS.md` link) was already fixed by pinning it to a commit.
- New `tests/extratools.Tests.ps1` (Windows PowerShell 5.1 and PowerShell 7) covers hash-page parsing, update-version comparison, install/verify state from fixture folders and the report section.

---

## [3.2] - 2026-11-28

### 🚀 Added
- **Extra Test Tools download manager** (batch Main Menu Option 7, PS menu option 22): downloads portable third-party test tools from official sources into `Tools\<ToolName>\`, the same way Option 5 fetches the Sysinternals Suite. Nothing is installed.
  - Automatic: CrystalDiskInfo 9.9.5, CrystalDiskMark 9.0.3 (MIT, official CrystalMark SourceForge project), LibreHardwareMonitor (MPL-2.0, latest GitHub release), Prime95 30.19b20 (GIMPS EULA, mersenne.org link), BlueScreenView x64 (NirSoft freeware).
  - Browser only: CPU-Z (CPUID terms forbid automated requests) and HWiNFO64 (free version allows commercial use only for a 14-day evaluation).
- **Data-driven tool catalog** (`$script:ExtraToolCatalog`): one entry per tool with URL or GitHub repo, package type, minimum size, SHA-256, main EXE, license and homepage.
- **Download verification**: minimum-size check, SHA-256 against the GitHub release asset digest or a pinned catalog hash (mismatch deletes the file), and Authenticode check on the main EXE (`HashMismatch` fails the install). Each tool folder gets a `SOURCE.txt` with URL, version, hash and signature result.
- **`-DownloadTool` parameter** for scripted use: `Menu`, `List`, `All`, or catalog keys (`-DownloadTool CrystalDiskInfo,Prime95`). Honors `-DownloadDir`; returns exit code 1 if any tool fails.
- **`Invoke-FileDownload`**: shared curl.exe -> BITS -> Invoke-WebRequest downloader, now used by both the GPU tool downloads and the Extra Test Tools manager.

### 🔧 Changed
- **Batch launcher menu**: Help moved from Option 7 to 8, Exit from 8 to 9.
- **GPU tool downloads** (MSI Afterburner, FurMark) now use `Invoke-FileDownload`. Behavior is unchanged except that curl.exe now fails on HTTP errors (`--fail`) instead of saving the error page, and the cert bypass for VPN/TLS-inspection environments is kept for these two installers only. Extra Test Tools downloads keep certificate validation on, since their hash checks rely on it.

### 🧪 CI
- **Batch File Check smoke test** now exits with Option 9.

---

## [3.1] - 2026-11-18

### 🔧 Fixed
- **AutoRun interactivity**: Report-open prompt (`Read-Host`) in `New-Report` now wrapped in `if (-not $AutoRun)`, preventing `-AutoRun` mode from blocking on interactive input.
- **Netstat connection count**: `Test-Network` now filters `netstat -an` output to lines matching `TCP|UDP` before counting, excluding header rows and blank lines that inflated the reported connection count.
- **DWM Composition state**: `Test-GPU` now reads the actual `Composition` DWORD from `HKLM:\SOFTWARE\Microsoft\Windows\Dwm` instead of hardcoding "Enabled"; correctly reports "Disabled" when DWM hardware acceleration is off.
- **`$script:TestResults` scoping**: All 17 unqualified `$TestResults` references in `New-Report` and `Show-Menu` updated to `$script:TestResults` for explicit, consistent scoping.
- **Network latency duration**: `Test-NetworkLatency` now records actual elapsed milliseconds; was hardcoded to `0`.
- **Argument splitting in `Invoke-Tool`**: Switched from `.Split(' ')` to `-split '\s+'` so multi-space gaps in argument lists don't produce empty array elements passed to tool executables.
- **Dead code in `Show-Menu`**: Removed commented-out duplicate GPU sub-menu block (`12a`/`12b`/`12c`) that was never executed.
- **Stale test-suite count in batch launcher**: Auto-run notice no longer claims a hardcoded "16 test suites."
- **Batch launcher input handling**: Main, GPU Tools and GPU Download menus now share one prompt routine that clears the previous answer (pressing Enter no longer re-runs the last option) and, after 5 empty answers in a row, shows a message and exits instead of looping forever when run without a keyboard (CI, RMM tools).
- **Quote crash in batch menus**: Menu input is compared with delayed expansion (`!var!`), so typing a stray `"` no longer crashes the launcher.
- **GPU menu prompt**: Said "(1-5)" while offering 6 options.
- **Batch file line endings**: `.bat` files were stored LF-only, which cmd.exe can mis-parse around labels; `.gitattributes` now forces CRLF, including in release ZIPs.
- **Broken Issues link**: `docs/TROUBLESHOOTING.md` linked `../../issues`, which 404s on GitHub; it now uses the full Issues URL.
- **Commit Message Format link in CONTRIBUTING**: The heading's emoji carried an invisible variation selector, so GitHub's anchor didn't match the table-of-contents link; the selector is removed.

### 🧪 CI
- **Batch File Check workflow**: No longer hangs for hours running the interactive menu. It now checks labels and line endings, smoke-tests the menu, and verifies the no-input exit; `actions/checkout` updated to v7.
- **Markdown Link Check workflow**: Had failed on every run because `setup-node` was told to cache npm without a lock file. The cache setting is removed, `actions/checkout` is updated to v7, and `markdown-link-check` is pinned to 3.15.0. A new `.markdown-link-check.json` sets per-link timeouts, retries on 429 and accepts 403 from download sites that block CI runners, and the job has a 10-minute limit.

---

## [2.6] - 2026-06-22

### 🚀 Added
- **PNWC Startup Banner**: Branded ASCII art header (`######  ##  ##  ##    ##  ######`) painted on launch with `Clear-Host` first to eliminate PowerShell startup noise. Shows version, contact, capability summary, timestamp, computer name, and drive. Pure 7-bit ASCII — no UTF-8 box characters that mangle on cp1252 console hosts.
- **`Invoke-GPUToolDownload` function**: New PS1 function handles automated download of MSI Afterburner and FurMark via curl.exe → BITS → IWR cascade with minimum file-size validation. Accepts `-DownloadGPUTool` and `-DownloadDir` script parameters so the batch launcher can invoke it cleanly via `-File` mode.
- **Batch: GPU Tools Manager Option 5 — Download GPU Tools Automatically**: Auto-downloads MSI Afterburner (MSI CDN) and FurMark (Geeks3D) directly to the `Tools\` folder without opening a browser. Old Option 5 (Return) moved to Option 6.

### 🔧 Fixed
- **Network Speed Test — full engine rewrite**: Replaced single-method `Invoke-WebRequest` approach with a three-method cascade: **curl.exe** (primary, WinHTTP/Schannel, native TLS 1.3) → **BITS** (fallback, also WinHTTP) → **Invoke-WebRequest** (last resort with TLS workarounds). Resolves systematic handshake failures on Cloudflare and OVH under Mullvad VPN and similar environments where `.NET ServicePointManager` bypass fires too late in the TLS stack.
- **Network Speed Test — dead URL**: Replaced `speed.hetzner.de` (hostname retired, DNS failure on all systems) with `speedtest.tele2.net/10MB.zip` in the HTTP fallback slot.
- **Network Speed Test — TLS negotiation**: Enabled TLS 1.2/1.3 additively before each IWR attempt with per-protocol fallback, restored afterward. Prevents silent failures on PowerShell 5.1 systems that default to TLS 1.0/1.1.
- **Network Speed Test — PowerShell 7+ cert bypass**: Added `-SkipCertificateCheck` for PowerShell 7+ where `Invoke-WebRequest` uses `HttpClient` and ignores `ServicePointManager` callbacks.
- **Network Speed Test — status reporting**: Reset `$status` to `SUCCESS` on a successful download so an earlier `Get-NetAdapter` failure no longer mislabels a working speed test as `FAILED`.
- **Batch Launcher — GPU download parser errors**: `setlocal enabledelayedexpansion` caused `!` characters in inline PowerShell strings (e.g. `heat!`) to be consumed by cmd.exe before PowerShell received the script, producing `Missing closing '}'`, `The Try statement is missing its Catch or Finally block`, and `Unexpected token ')'`. Fixed by moving all download logic into `Invoke-GPUToolDownload` in the PS1; batch now calls `-File "%SCRIPT_PS1%" -DownloadGPUTool "..." -DownloadDir "..."`.
- **WHEA false positive**: Level 4 informational events from `Microsoft-Windows-WHEA-Logger` — including "WHEA has started" (Event ID 1) which fires on every Windows boot — triggered "Hardware errors detected" on all healthy systems. Added `Where-Object { $_.Level -le 3 }` to restrict to Warning/Error/Critical only.
- **Disk performance — silent regex failure**: `"Write: ([\d\.]+) MB/s.*Read: ([\d\.]+) MB/s"` used `.*` which cannot cross newlines in PowerShell `-match`. Write and Read speeds are stored on separate output lines, so the regex never matched on any system and disk performance recommendations never fired. Split into two independent `if (-match)` blocks.
- **Battery false positive on desktops**: `$powerInfo.Output -match "Battery"` matched the string `"No battery (desktop)"` emitted by desktop systems. Changed to `"Battery: "` (colon + space) which only matches actual battery data lines.
- **Wi-Fi NIC false positive**: 802.11n adapters at 100 Mbps incorrectly triggered "Physical network adapter running at 10/100 Mbps — Upgrade to Gigabit Ethernet." Added `Wi-Fi|Wireless|WLAN` to the adapter line exclusion pattern.
- **SMART detection — missing status**: `"Unhealthy"` `HealthStatus` from `Get-PhysicalDisk` was absent from the recommendations pattern match. Added alongside `Warning|Caution|Failed|Degraded`.
- **Windows Update — duplicate recommendations**: Two separate check blocks both fired `"ACTION: N Windows update(s)"` for any `pendingCount > 0`. Removed the early duplicate block; all Windows Update recommendations consolidated into a single block.
- **Windows Update — 1–5 pending gap**: Removing the early duplicate left systems with 1–5 pending updates producing no recommendation. Added `elseif ($pendingCount -gt 0)` branch to the consolidated block covering the full range: `>20` WARNING, `>5` INFO, `>0` ACTION, `0` GOOD.
- **GPU VRAM detection — REG_BINARY crash**: `Get-AccurateVRAM` silently fell back to the WMI 4 GB cap when `HardwareInformation.qwMemorySize` was stored as `REG_BINARY` (byte array) instead of `REG_QWORD`. Direct `[int64]` cast threw and was swallowed by bare `catch {}`. Now detects the registry type and converts via `[System.BitConverter]::ToInt64()`.
- **GPU memory — dangling cross-reference**: On multi-GPU systems without available performance counters, per-adapter entries pointed to a "GPU-Memory-Total" aggregate section that was never written (its guard required both `$gpuCount -gt 1` AND `$countersAvailable`). Cross-reference now only appears when the aggregate section will actually be present.
- **Disk performance — exception not recorded**: A disk test exception (`%TEMP%` write denied, out of disk space, etc.) printed a console warning but wrote nothing to `$TestResults`, making the failure invisible in the report and excluded from pass/fail counts. Catch block now records `Status="FAILED"`.
- **OS Health — DISM error coverage restored**: A prior false-positive fix removed `"error"` from the recommendations regex, inadvertently dropping `"DISM encountered an error"`. Restored via `"DISM encountered|could not perform the requested operation"`.
- **OS Health — false-positive guard**: Added `"No integrity violations"` to the `-notmatch` exclusion list to prevent false corruption warning from DISM `/CheckHealth` output on clean systems.
- **OS Health — non-English Windows**: DISM and SFC output is localized; English phrase matching silently produced false-healthy results on non-English corrupt systems. DISM exit code (0 = clean, 11 = repairable, other = error) now captured and embedded as a language-neutral signal.
- **Windows Update — search failure unhandled**: A running-but-broken WU service caused the COM search call to throw, writing "Search failed: ..." to output but triggering no recommendation. A WARNING recommendation is now emitted when search failure is detected.
- **NVIDIA SMI — exit code ignored**: Both `nvidia-smi` invocations stored `Status="SUCCESS"` unconditionally. GPU driver errors (driver not loaded, device unavailable) were silently recorded as passing. Exit code is now checked and mapped correctly.
- **Tool output — clockres and du EULA**: Neither `clockres` nor `du` were in the `-accepteula` injection list. On systems without prior EULA acceptance cached in the registry, both tools wrote the full Sysinternals license text into their report sections instead of actual data. Added to the list alongside `psinfo`, `pslist`, `handle`, `autorunsc`.
- **Tool output — autorunsc usage help instead of entries**: `autorunsc -a -c` caused autorunsc's parser to consume `-c` as the selection type argument for `-a` (character `c` = Codecs only), leaving no CSV flag — tool printed usage/help instead of autorun entries. Changed to `-c` only; default behavior is logon startup entries in CSV format.
- **Tool output — NativeCommandError formatting in reports**: `2>&1` in `Invoke-Tool` causes PowerShell 5.1 to wrap native-process stderr lines as `NativeCommandError` objects. `Out-String` serializes these as multi-line blocks containing `CategoryInfo`, `FullyQualifiedErrorId`, and `At <path>:line` context. `Convert-ToolOutput` now skips lines matching these patterns.

### 📈 Changed
- GPU Tools Manager sub-menu renumbered: old Option 5 (Return to Main Menu) is now Option 6; new Option 5 is Download GPU Tools Automatically.
- Startup banner replaces simple 4-line version header; `Clear-Host` precedes the banner to eliminate PowerShell startup noise.

---

## [2.5] - 2026-05-01

### 🚀 Added
- **TLS 1.3 Support**: Rewrote download engine to support modern TLS 1.3/1.2 protocols via bitwise OR mask, preventing "Connection Closed" errors on Microsoft CDNs.
- **Enhanced GPU Reporting**: Implemented registry-level VRAM detection to bypass the 4GB WMI truncation bug; now accurately reports high-end cards (e.g., RTX 5070 12GB).
- **Multi-GPU Intelligence**: Added system-wide GPU memory aggregation for machines with both iGPU and discrete graphics.
- **Expanded NIC Filtering**: Added ZeroTier, AnyConnect, GlobalProtect, Fortinet, and more to the virtual adapter exclusion list.

### 🔧 Fixed
- **Launcher Awareness**: Fixed a critical bug where the script failed to detect the .bat launcher on PowerShell 5.1.
- **Network Speed Logic**: Switched Mbps calculations to base-10 to match ISP reporting and added a 1MB sanity floor to prevent false "slow internet" warnings from error pages.
- **Storage Diagnostics**: Rewrote disk performance tests to use `WriteThrough` flags, ensuring real disk throughput is measured rather than system cache.
- **Recommendation Engine**: Refined regex logic to eliminate false positives for "System Corruption" and "Windows Update Stopped" (now checks StartType).
- **Security**: Implemented `try/finally` blocks to ensure system SSL certificate callbacks are always restored to default state after testing.

### 📈 Changed
- Updated Sysinternals Suite size estimate to ~170MB.
- Increased download timeout to 180s to accommodate larger payloads on slower links.
- "EXCELLENT" status now only triggers if zero warnings/critical issues are found by the engine.

---

## [2.4.0] - 2026-04-23

### Fixed

**Network — Latency Test**
- `$targetPort` was never defined, causing `Test-NetConnection` to receive `Port=0` and throw a
  validation error on every run — latency test now correctly runs as ICMP-only with no port argument
- `Test-NetConnection -InformationLevel Detailed` removed; it requires a valid port and is
  unnecessary for basic ping latency measurement
- `PsPing` was called with `IP:Port` format instead of bare IP for ICMP mode
- `PsPing` result regex was too strict — minor whitespace variations in output caused results to be
  silently dropped; regex now uses flexible `\s*` matching
- Added debug output line showing raw PsPing tail when parsing still fails, making future
  diagnosis possible without re-running the test

**Network — Speed Test**
- Single hardcoded Hetzner HTTPS URL failed under VPN/proxy TLS interception (Mullvad, Tailscale,
  corporate proxies) with no fallback — replaced with a 3-URL chain: Cloudflare, Hetzner HTTP, OVH
- Added per-attempt SSL certificate validation bypass to handle MITM interception; bypass is
  scoped to the request and restored immediately after each attempt regardless of success or failure
- Added minimum file size check (1000 bytes) to prevent a firewall error page from being recorded
  as a successful download result

**Network — Recommendations**
- Virtual and VPN adapters (VMware VMnet, Hyper-V vEthernet, Tailscale, Mullvad, WireGuard,
  TAP-Windows, OpenVPN) were incorrectly flagged as "slow physical NICs" at 100 Mbps
- Recommendation engine now iterates adapter lines individually and excludes known virtual/VPN
  adapter name patterns before applying the slow-speed check

**Reports — Output Location**
- Reports were saving to the script root directory; now saved to a `Reports\` subfolder
- `Reports\` folder is created automatically on first report generation
- Energy report (`powercfg /energy`) redirected into `Reports\` alongside text reports
- Write-access test updated to target `Reports\` folder; error messages now include the specific
  path that failed

**Reports — Encoding**
- Report files written as UTF-8 caused Unicode bullets (`•`) and arrows (`→`) to render as
  mojibake (`â€¢ â†'`) in Notepad and legacy text viewers
- Switched `Out-File` encoding from UTF8 to ASCII throughout report generation
- Replaced all Unicode bullet (`•`) characters with `*` and arrow (`→`) characters with `->`
- Removed Unicode box-drawing characters (`└─`) from PowerShell menu display strings
- Script file is now fully 7-bit ASCII — no encoding surprises in any editor or viewer

**Batch Launcher**
- Sysinternals Suite auto-download used a single HTTPS URL with no SSL bypass — same VPN/proxy
  TLS interception issue as the PS1 speed test; same fix applied
- `VERIFY` section exit-code branching silently swallowed function output, producing misleading
  success messages regardless of actual result; simplified to direct output display
- Stale reference to legacy `SystemTester_FIXED.ps1` filename removed from error message
- EXIT screen updated to show correct `Reports\` subfolder path

---

## [2.21.0] - 2025-09-02

### Added
- Tool integrity verification with digital signature checking for all Sysinternals executables
- Dual report system: timestamped Clean Summary and Detailed output saved as separate `.txt` files
- Batch launcher (`SystemTester.bat`) with reliable admin elevation and interactive menu
- GPU Tools Manager — batch menu option 6 for managing NVIDIA, AMD, and GPU-Z testing utilities
- Enhanced GPU testing: multi-GPU support, NVIDIA-SMI integration, AMD driver detection via registry
- DirectX diagnostics via `dxdiag`, OpenGL registry check, hardware-accelerated GPU scheduling detection
- Windows Update integration — checks pending updates, lists titles and classifications, reports service status
- WHEA hardware event log scan covering last 7 days
- Network speed and latency testing (initial implementation: `Test-NetConnection`, `PsPing`)
- Launcher awareness detection — script detects if launched via batch file for context-aware messages
- `Test-OSHealth` — runs DISM `/ScanHealth` and SFC for OS integrity (admin only)
- `Test-StorageSMART` — collects health status and media type from physical disks
- `Test-Trim` — checks SSD TRIM enablement status via `fsutil`
- `Test-NIC` — captures active network adapter details including link speed and MAC address
- `Test-GPU` — GPU and display configuration with DirectX and OpenGL information
- `Test-Power` — battery status and `powercfg /energy` report generation (admin only)
- `Test-HardwareEvents` — WHEA error log scan
- Support for additional Sysinternals tools: `sigcheck`, `contig`, `diskext`, `listdlls`, `clockres`
- `-AutoRun` parameter for unattended full-suite execution with automatic report generation
- Color-coded console output (green/yellow/red) for all test results and recommendations
- Recommendations engine — dynamically generated findings covering memory, CPU, disk, SMART,
  TRIM, network, GPU drivers, Windows Update, and WHEA events
- GPU sub-menu options: `12a` (basic info), `12b` (vendor-specific), `12c` (GPU memory)
- GPU-Z download assistant with file size validation in batch launcher

### Fixed
- Memory usage calculation: `FreePhysicalMemory` (reported in KB) was not being converted
  correctly, causing inflated usage percentages

### Changed
- Admin elevation method replaced: `net session` check swapped for PowerShell
  `WindowsPrincipal.IsInRole` with `FLTMC` as fallback — more reliable on systems where the
  Server service is disabled
- Interactive menu expanded to 18 options
- Report executive summary now includes total tests, success/failure counts, success rate, and duration
- Detailed report output cleaned and limited to first 40 lines per tool to reduce file size

---

## [2.0.0] - 2024-11-01

### Added
- Complete rewrite with modular function structure
- Interactive menu system with numbered options
- Recommendations engine (initial version)
- Improved report formatting with section headers

### Changed
- Monolithic script refactored into discrete test functions
- All WMI calls migrated to CIM instances for better performance and PowerShell 7 compatibility

---

## [1.0.0] - 2024-01-01

### Added
- Initial release
- Core Sysinternals tool runner: `psinfo`, `coreinfo`, `pslist`, `handle`, `clockres`, `autorunsc`, `du`
- Basic system information collection (OS, CPU, RAM, storage)
- Single text report output
- Manual Sysinternals installation required

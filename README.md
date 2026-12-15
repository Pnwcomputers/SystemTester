# Portable Sysinternals Windows System Testing Utility

<p align="center">
  <img src="assets/systemtester.png" alt="Thumb-drive friendly, no-install Windows hardware health check toolkit powered by Sysinternals and PowerShell." width="600"/>
</p>

![Automation Level](https://img.shields.io/badge/Automation-Zero%20Touch-green)
![Windows Support](https://img.shields.io/badge/Windows-10%20%7C%2011-blue)
![PowerShell Version](https://img.shields.io/badge/PowerShell-5.1%2B-blue)
![Enterprise Ready](https://img.shields.io/badge/Enterprise-Ready-purple)
![GitHub issues](https://img.shields.io/github/issues/Pnwcomputers/SystemTester)
![Maintenance](https://img.shields.io/badge/Maintained-Yes-green)
<img src="https://img.shields.io/github/downloads/Pnwcomputers/SystemTester/total.svg">

**Thumb-drive friendly, no-install Windows hardware health check and malware triage toolkit** powered by **Sysinternals** and **PowerShell**.

A zero-dependency PowerShell solution that runs a comprehensive, curated set of Sysinternals and Windows diagnostic tools. Raw data is automatically processed into two clean deliverables: a **Clean Summary Report** (de-noised, human-readable, with recommendations) and a **Detailed Report** (full tool outputs).

**Target Use Cases:**
* Field diagnostics and client handoff reports.
* Establishing system baseline health and performance metrics.
* Bench technician malware triage and initial threat hunting.
* Quick hardware bottleneck identification (15–40 minute runtime based on system performance).

---

## 🚀 Key Features

* **Hardware & System Diagnostics:** Comprehensive checks covering CPU, memory, storage health, network stability, and driver integrity.
* **Malware Triage Layer:** Automated signature checks, system-process masquerade detection, unsigned DLL scanning, and VirusTotal hash lookups.
* **Event Log Threat Audit:** Native audit analyzing Defender history, security service crashes, event log clearing, and suspicious PowerShell execution.
* **GUI Launcher Integration:** One-key launching of pre-configured Process Explorer and Autoruns instances with EULAs pre-accepted and threat filters enabled.
* **Extra Test Tools:** Downloads portable disk, sensor, stress-test and BSOD tools from their official sources with SHA-256 and signature checks, runs them from the menu, re-verifies them, and adds CrystalDiskInfo SMART health and BlueScreenView crash-dump results to the report (Main Menu Option 7).
* **Self-Aware Detection Filtering:** Smart script block and path filtering prevents the toolkit from flagging its own execution during scans.

---

## 📋 Toolkit Menu Architecture

### Main Launcher Menu (Entry Wrapper)

| Option | Command | Description |
| :--- | :--- | :--- |
| **1** | Run Interactive Menu | Opens the primary PowerShell sub-menu (options 1–23) for targeted testing and threat triage. |
| **2** | Run ALL Tests Automatically | Launches the entire diagnostic suite sequentially in zero-touch automated mode. |
| **3** | Fix PowerShell Execution Policy | Resolves local execution policy restrictions blocking PowerShell script execution. |
| **4** | Verify Tool Integrity | Audits digital signatures on bundled Sysinternals binaries, then re-checks each downloaded extra test tool against the SHA-256 recorded at download and its signature. |
| **5** | Download/Update Sysinternals Suite | Automatically fetches or updates the required Sysinternals toolkit binaries. |
| **6** | GPU Testing Tools Manager | Configures and manages optional GPU diagnostic utilities. |
| **7** | Extra Test Tools | Downloads, runs and update-checks portable third-party test tools (disk health, disk speed, sensors, CPU/RAM stress, BSOD analysis) kept in `Tools\`. |
| **8** | Help / Troubleshooting | Displays common error resolutions, execution policy guides, and usage details. |
| **9** | Exit | Safely closes the utility launcher. |

---

### Interactive Diagnostics Sub-Menu (Main Menu Option 1)

| Option | Category | Description |
| :--- | :--- | :--- |
| **1–15** | Hardware & System Diagnostics | Storage health, memory stress, CPU benchmarks, driver checks, and network performance. |
| **16** | Full Suite Execution | Zero-touch sequential execution of all sub-menu diagnostic tests, including the extra tools checks (23). |
| **17–18** | Reports & Maintenance | Custom report generation, log cleanup, and workspace reset tools. |
| **19** | Malware & Threat Scan | Standalone 4-pass triage scan (Autoruns, Process Explorer, ListDLLs, Event Audit). |
| **20** | GUI Threat Launchers | Pre-configured Process Explorer & Autoruns threat-hunting shortcuts. |
| **21** | Event Log Threat Audit | Standalone 14-day lookback audit for high-signal indicators of compromise (IoCs). |
| **22** | Extra Test Tools | Same download / run / update menu as Main Launcher Option 7. |
| **23** | Extra Tools Checks | Inventory and integrity of downloaded extra tools, CrystalDiskInfo SMART health and BlueScreenView crash dumps, saved into the report. |

---

## 🧰 Extra Test Tools (Main Menu Option 7)

Portable third-party test tools that work as part of SystemTester: downloaded from official sources (nothing is installed), kept on the drive under `Tools\<ToolName>\`, run from the same menu, re-verified by Option 4, and included in Run ALL and the report.

| Tool | Use | Source | License | In the report |
| :--- | :--- | :--- | :--- | :--- |
| CrystalDiskInfo | SMART health, temperature and wear | Official CrystalMark project on SourceForge | MIT | Yes: health status per drive (`/CopyExit`) |
| CrystalDiskMark | Disk read/write benchmark | Official CrystalMark project on SourceForge | MIT | Run from menu |
| LibreHardwareMonitor | Live temps, fans, voltages, clocks | GitHub releases (latest) | MPL-2.0 | Run from menu (asks for admin) |
| Prime95 | CPU / cache / RAM torture test | mersenne.org download link | GIMPS EULA | Run from menu (asks first: heavy heat) |
| BlueScreenView | Which driver caused each BSOD | nirsoft.net | NirSoft freeware | Yes: crash dumps and blamed drivers (`/stext`) |
| CPU-Z | CPU, board and memory details | Opens cpuid.com (CPUID's terms forbid automated requests) | Freeware | Run from menu once extracted |
| HWiNFO64 | Full hardware inventory and sensors | Opens hwinfo.com (free version is 14-day evaluation for commercial use) | Freeware / Pro | Run from menu once extracted |

**In the menu:** type a tool's number to download or update it (`1` or `1,3`), `R` and its number to run it (`R1`), `A` for every automatic tool, `U` to check official sources for newer versions, `V` to verify downloaded tools, and `O` to open the `Tools` folder. `[OK]` marks a downloaded tool. CPU-Z and HWiNFO64 only open their download page; they count as "page opened", not installed, until you extract their ZIP into the folder the menu shows.

**Verification on every download:** minimum size check; SHA-256 against the GitHub release digest, NirSoft's published hash page (BlueScreenView), or a hash pinned in the catalog (CrystalDiskInfo, CrystalDiskMark, Prime95); and an Authenticode check on the main EXE. A hash mismatch or a tampered signature (`HashMismatch`) deletes the download. CrystalDiskInfo and CrystalDiskMark must also be signed by `CrystalMark Inc.`; an unsigned EXE or another publisher fails the install. Each tool folder gets a `SOURCE.txt` with the URL, version, download hash, main EXE hash and signature result.

**After download:** Option 4 and every launch re-check the main EXE against the hash in `SOURCE.txt` and its signature. A tool that fails is not started and is flagged in the report. Tools downloaded with v3.2 have no EXE hash recorded yet; re-download them once to enable that check.

**In the report (Run ALL, AutoRun, sub-menu 23):** an inventory of downloaded tools with their integrity state, CrystalDiskInfo's health status per drive, and BlueScreenView's crash-dump count and blamed drivers. Both tools need administrator rights and are skipped, with a note, when they are not downloaded. CrystalDiskInfo Caution/Bad drives and any crash dumps add recommendations.

**Newer versions:** CrystalDiskInfo, CrystalDiskMark and Prime95 download a pinned version whose SHA-256 is in the catalog. Before each download, and with `U`, SystemTester checks SourceForge and mersenne.org and says when a newer release is out. It still downloads the pinned, hash-checked version; a newer one needs an updated catalog entry or a newer SystemTester release. LibreHardwareMonitor and BlueScreenView always fetch the newest release.

**Scripted use:**

```powershell
.\SystemTester.ps1 -DownloadTool List                            # catalog and install state
.\SystemTester.ps1 -DownloadTool All                             # every automatic tool
.\SystemTester.ps1 -DownloadTool CrystalDiskInfo,Prime95          # specific tools
.\SystemTester.ps1 -DownloadTool All -DownloadDir D:\Tools         # custom folder
.\SystemTester.ps1 -DownloadTool Verify                          # re-check downloaded tools (exit 1 on a problem)
.\SystemTester.ps1 -DownloadTool Updates                         # newer versions? (exit 1 if one is out)
```

**Adding a tool:** add one `[ordered]@{ ... }` entry to `$script:ExtraToolCatalog` in `SystemTester.ps1` (field list is documented above the catalog). Only add tools whose license allows free commercial use and scripted download from an official URL. Set `Signer` only to the publisher read from the vendor's own signed EXE.

---

## ⚙️ Requirements & Execution Notes

* **Privileges:** Administrator rights recommended. Elevation is required for Security Log auditing, unsigned DLL checks (`ListDLLs`), and complete registry autostart scanning.
* **Dependencies:** Requires the [Sysinternals Suite](https://learn.microsoft.com/en-us/sysinternals/downloads/sysinternals-suite). Option 5 in the Main Launcher Menu auto-downloads the suite if missing.
* **Privacy Guarantee:** VirusTotal API lookups submit **SHA-256 file hashes only**. No actual binaries or local system files are ever uploaded (`VirusTotalSubmitUnknown` remains disabled).

---

## Unified PNWC reporting and offline recovery

Full Windows: add `-ExportStructured` to produce CSV, JSON and branded HTML check
summaries alongside the existing text reports. Recovery Edition always produces
JSON, CSV and HTML with a common RunId and compatible CSV column names; statuses
remain edition-specific, and JSON check payloads differ. No health clearance
is implied by either format.

In recovery mode, explicitly select an offline Windows drive letter:

```powershell
.\SystemTester-Recovery.ps1 -ReportDir X:\PNWC-Logs -OfflineDrive D: -MaxEvents 50
```

Select the correct drive using volume inventory first. This collects candidate
Windows kernel version and SYSTEM hive presence, BitLocker provider observations,
crash dump metadata, up to 250 OEM INF files, and a bounded number of System and
Application event records (no event message bodies). Missing providers or paths
are reported as unavailable. No offline registry hive is mounted, no driver
packages are loaded, and no encrypted drive is unlocked. This is not a full
offline OS or malware analysis. Reports must be stored outside the selected
drive; drive-letter aliases and concurrent remapping are not a forensic barrier.

See [WinPE Builder](https://github.com/Pnwcomputers/PNWC-WinPE-Builder) for
integration; test with disposable VM disks before customer use.

## Recovery Edition (WinPE companion)

For authorized Windows deployment and recovery, the standalone
`SystemTester-Recovery.ps1` collects visible disk, partition, volume,
firmware, CPU, memory, network adapter and device-problem inventory. It
reports missing providers explicitly and does not make a hardware health
or malware-clearance judgment. No Sysinternals binaries or downloads are
required. It does not run benchmarks or stress tests, unlock drives, write
to offline installations, or initiate network requests.

Use an existing, explicitly chosen report folder on approved media:

```powershell
powershell.exe -NoProfile -NonInteractive -File .\SystemTester-Recovery.ps1 -ReportDir X:\PNWC-Logs
```

In WinPE, X: is normally volatile RAM; export needed reports before reboot.
The JSON, CSV and HTML bundle uses a unique identifier per invocation. Exit 0 means available queries
completed (an empty device-problem list is valid); 2 means at least one
provider or inventory is unavailable; 1 means setup or report failure.
Exit 2 also covers a bounded inventory that omitted entries (`Partial`).
Do not treat any exit code as a health pass. Reports contain local system
information; review before sharing.

The [PNWC WinPE Builder](https://github.com/Pnwcomputers/PNWC-WinPE-Builder)
integration is optional and accepts a reviewed local copy and expected SHA-256.
A full ADK build and VM/physical boot test remain required. Microsoft limits
WinPE to [deployment and recovery](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/winpe-intro/);
use the standard SystemTester suite under full Windows for validation.

## Automated reports and CSV export

Double-click the launcher and select **2** for the full suite, or start it
directly without prompts:

```powershell
powershell.exe -NoProfile -NonInteractive -File .\SystemTester.ps1 -AutoRun
powershell.exe -NoProfile -NonInteractive -File .\SystemTester.ps1 -AutoRun -ExportCsv -ReportDir "D:\Bench Reports"
$LASTEXITCODE
```

Use an authorized Windows endpoint; the existing full suite still includes
the network and malware triage checks described above. Direct `-AutoRun` does
not elevate, repair prerequisites, or stop for keyboard input.

| Exit | Meaning | Next step |
| --- | --- | --- |
| `0` | Reports saved; no recorded check execution failures. Skips and findings are possible. | Review the Clean Summary and coverage. This is not a machine health pass. |
| `1` | Setup or an unexpected top-level error prevented normal completion. | Read the console message; verify the Sysinternals directory and permissions. |
| `2` | Reports saved with one or more recorded check failures. | Inspect the Detailed Report for the failing tool and its native exit code, when available. |
| `3` | The report bundle could not be saved. | Check free space and write ACLs or rerun with another `-ReportDir`. |

By default, text reports go to the script's `Reports\` folder. Pass
`-ReportDir` to select a local or approved writable UNC directory; the script
does not map drives, create shares, or transmit data on its own. A relative
path is resolved against the calling PowerShell location. The optional
`-ExportCsv` writes one row per recorded check using schema version 1:
`SchemaVersion`, `RunId`, `RecordedUtc`, `Tool`, `Description`, `Status`,
`DurationMs`, `NativeExitCode`. Timestamp and ID identify a bundle, not the
machine or individual check start time. Text and CSV are UTF-8. The CSV omits
raw output; the detailed text and optional energy report can contain
machine/user names and paths. Store and share them accordingly.

See [Troubleshooting reports](docs/TROUBLESHOOTING.md#reports).

## Toolkit case reports and bounded offline evidence

Both editions accept optional `-CaseRoot` and `-CaseId` together instead of
`-ReportDir`. The existing standalone report options and process exit codes
remain available. Case mode writes a shared stage JSON record and report
artifacts under one case, using the bundled `toolkit/PNWC.Toolkit.psm1`.

```powershell
.\SystemTester-Recovery.ps1 -CaseRoot E:\PNWC-Cases -CaseId JOB-1042 -OfflineDrive D:
.\SystemTester.ps1 -AutoRun -ExportStructured -CaseRoot E:\PNWC-Cases -CaseId JOB-1042
```

Recovery now also requires the adjacent `SystemTester-Offline.psm1`. Copy
that helper with the recovery script, or stage the pinned toolkit bundle in
WinPE Builder. The case folder must be on approved output media, outside the
selected offline drive. The full Windows suite retains its existing live
diagnostic behavior; case mode changes report storage and records status.

Selected offline observations are read-only and explicitly limited:

| Evidence | Default bound | What it establishes |
| --- | --- | --- |
| Windows candidate | Two fixed paths | Kernel and SYSTEM files were visible; no hive loading, boot or integrity verdict. |
| BitLocker | One selected volume; three status methods | Protection, conversion and lock status when the provider permits. No key or protector queries and no unlock. |
| OEM INF files | 250 matching entries, `-MaxDriverFiles` | Nonrecursive file metadata, without parsing packages or loading drivers. |
| Minidumps | 50 matching entries, `-MaxCrashFiles` | File metadata in enumeration order; no dump parsing and no newest-first claim. MEMORY.DMP is a separate fixed-file observation. |
| Crash dump bug check headers | MEMORY.DMP plus 50 minidumps, `-MaxCrashFiles`; 96 bytes each | Bug check code and four parameters from kernel dump headers (`PAGEDU64`/`PAGEDUMP`). User-mode or short headers are reported as unrecognized. No symbols, stack or faulting module; a code is a lead, not a root cause. |
| Shutdown, bug check and storage events | 50 records, `-MaxEvents` | System-log Kernel-Power 41, EventLog 6008, WER 1001, disk 7/11/51/153 and NTFS 55, newest first, metadata only. No match does not prove a healthy disk; a cleared log hides history. |
| Startup Repair log | Last 64 KiB and 200 lines of `SrtTrail.txt` | Recorded Startup Repair text (UTF-16LE or UTF-8), control characters removed; truncation marked `Partial`. The log's own conclusions are not verified. |
| Servicing markers | Three fixed files | Visibility, size and time of `WinSxS\pending.xml`, `WinSxS\reboot.xml` and `Logs\CBS\CBS.log`; contents are not opened. |
| System/Application events | 50 records each, `-MaxEvents` | IDs and provider/time metadata; excludes messages and binary payloads. |
| EFS attribute sample | 250 entries total, `-MaxEfsEntries` | Encrypted attributes in Users and immediate profile children only; deeper directories are omitted. No decryption or key search. |

Filesystem traversal stops at its entry budget plus one lookahead, skips
reparse paths and reports omitted entries, errors and limits. `Partial` or
`Unavailable` never means a clean machine. An empty EFS sample does not prove
EFS absence. CIM status operations request a 10-second timeout each; event
provider parsing and filesystem I/O have no strict wall-clock deadline.
Concurrent path changes remain outside the reparse check guarantee.

The shared case status codes (`0/10/20/30/40`) describe the stage envelope;
they do not replace either edition's established process exits. Generate the
consolidated branded HTML using the toolkit's case report command described
in the [central operations manual](https://github.com/Pnwcomputers/PNWC-WinPE-Builder/blob/a410c1f909c858ebe45ba3afafed342d2aaf1aed/docs/OPERATIONS.md).
This integration is not production readiness: an ADK build, WinPE boot and
physical hardware/recovery verification remain unverified.

---

## 🛡️ Antivirus & AMSI False-Positives

Because security utilities contain strings, patterns, and signature checks targeting known threats, real-time antivirus engines or PowerShell AMSI may occasionally trigger an alert.

* **AMSI Content Warnings (`ScriptContainedMaliciousContent`):** Current builds assemble threat-search keywords dynamically at runtime. Ensure you are executing an official, unmodified `SystemTester.ps1` release.
* **Code Signing:** Authenticode-signing `SystemTester.ps1` with a trusted internal or commercial certificate clears execution friction across client endpoints.
* **Folder Exclusions:** For persistent bench use, add the toolkit working directory to **Windows Security → Virus & Threat Protection → Exclusions**.
* **Integrity Auditing:** Use Main Menu Option 4 to verify digital signatures on bundled Sysinternals binaries prior to deployment.

---

*Maintained by Pacific Northwest Computers · pnwcomputers@pm.me*

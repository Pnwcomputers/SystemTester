# To-do

The next steps for this project, in order. The bigger picture is in [ROADMAP.md](ROADMAP.md).

**Picking up work (people and AI sessions)**

1. Take the first open item that needs nothing and whose issue has the label `agent-ready`. Only Jon adds that label.
2. Check the item against the current code first. If it's wrong or already done, correct this file instead.
3. One item, one branch, one draft pull request. Put `Closes #<issue>` in it, and move the item to Done here in the same pull request.
4. If an earlier automated pull request is still waiting in this repository, stop. Don't start another.
5. Never merge, release, change secrets or settings, or call something tested that wasn't run. Say what was not tested.
6. Items that need Jon, hardware, Windows, a server, a live deploy or a decision wait for him. Prepare what you can and say so in the issue.

New ideas go in as proposals, at the end, marked "proposal" under From.

## Open

### ST-01: A nearly full drive gets a warning

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** The drive check writes free space with one decimal (`8.4%`), but the summary looks for whole numbers only (`\((\d+)%\)`). A drive with 8.4% free gets no warning; one with exactly 8% does.
- **Where:** `SystemTester.ps1` (line 510 writes it, lines 2651 to 2653 read it), `tests/reporting.Tests.ps1`
- **Done when:** a test with 8.4% free sees the critical warning, one with 50.5% free sees none, and one with 8% still sees it.
- **Issue:** none yet

### ST-02: "No malware indicators" is only said when every scan ran

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** The summary counts hits, and a scan that failed or was skipped has none. So the report can say "GOOD: No malware indicators in autoruns, processes, or event logs" when one of the three never ran.
- **Where:** `SystemTester.ps1` (malware section of the summary, lines 2797 to 2842), `tests/reporting.Tests.ps1`
- **Done when:** a test with a failed or missing scan sees a line naming what wasn't checked and no "GOOD" line, and a test with three clean scans still sees "GOOD".
- **Issue:** none yet

### ST-03: Windows damage found by DISM is reported even when SFC is clean

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** The warning needs a DISM or SFC problem and also no "clean" sentence anywhere in the text. A clean SFC sentence therefore hides a bad DISM exit code.
- **Where:** `SystemTester.ps1` (lines 2752 to 2766), `tests/reporting.Tests.ps1`
- **Done when:** tests cover bad DISM with clean SFC (warns), clean DISM with bad SFC (warns) and both clean (no warning).
- **Issue:** none yet

### ST-04: The launcher tells the truth about missing tools

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** In a batch file, a `)` inside `echo` text ends the block early unless it is written `^)`. On a PC without GPU-Z the menu shows both "[OK] GPU-Z.exe - Installed ( bytes" and "Not installed"; the log of the batch check shows it. The same slip at line 196 can print "Completed successfully." after a failed run.
- **Where:** `SystemTester.bat` (lines 196, 463, 465 and 482, then search for others), `.github/workflows/batch-lint.yml`
- **Done when:** the batch check fails if "[OK] GPU-Z" appears on a machine without GPU-Z, and it passes.
- **Issue:** none yet

### ST-05: The launcher finds the NVIDIA tool where current drivers put it

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** `SystemTester.ps1` (line 1985) says current drivers put `nvidia-smi` on the system path and looks there first. The launcher checks only the old folder, so it can say "Not installed" on a PC that has it.
- **Where:** `SystemTester.bat` (lines 471 and 580)
- **Done when:** both places look on the path first and in the old folder second, and the batch check still passes. Jon sees it on a PC with an NVIDIA card in ST-09.
- **Issue:** none yet

### ST-06: Reports from a PC with two graphics cards can be compared

- **Milestone:** M4
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** The report adds a row with the same name for each graphics card, and the comparison refuses a report that repeats a name. Some checks also use a different description when they fail than when they pass, so a check that went from good to failed shows up as two unrelated rows.
- **Where:** `SystemTester.ps1` (lines 592, 602, 894, 902 and about 2144), `Compare-SystemTesterReports.ps1` (line 61), `tests/reporting.Tests.ps1`
- **Done when:** a test report with two graphics cards compares without an error, and a check that goes from SUCCESS to FAILED is listed once, as changed.
- **Issue:** none yet

### ST-07: A check that crashes is listed as failed

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** Several error handlers write to the screen but add nothing to the results (around lines 421, 446, 1575 and 1659), so the check is missing from the report and `-AutoRun` can still end with exit code 0.
- **Where:** `SystemTester.ps1`, `tests/reporting.Tests.ps1`
- **Done when:** a test makes each of those checks throw and finds a FAILED row with its name.
- **Issue:** none yet

### ST-08: The documents give the right download size

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** The README and two guides say the Sysinternals download is about 35 MB. The launcher and the changelog say about 170 MB.
- **Where:** `README.md` (lines 152 and 299), `docs/INSTALLATION.md` (line 22), `docs/TROUBLESHOOTING.md` (line 9)
- **Done when:** all of them give the same size as the launcher, and the pull request says how the size was checked.
- **Issue:** none yet

### ST-09: Version 3.3 is run on a real PC and written down

- **Milestone:** M2
- **Needs:** Jon, hardware, Windows
- **From:** review of Dec 29
- **Why:** The automated tests use stand-ins for CrystalDiskInfo, BlueScreenView and the other tools.
- **Where:** a new dated record under `docs/`
- **Done when:** the record lists the PC, the version and the result of a full run with the extra tools downloaded, with no customer details in it.
- **Issue:** none yet

### ST-10: `-SkipNetwork` leaves out the network tests

- **Milestone:** M3
- **Needs:** Jon
- **From:** issue #44
- **Why:** The full plan is in the issue. It waits for Jon to approve it by changing its label to `agent-ready`.
- **Where:** as listed in the issue
- **Done when:** the acceptance criteria in issue #44 are met.
- **Issue:** #44

## Done

- ST-00: One roadmap and to-do list, a lint check that can fail, and the `build` and `test` checks the branch rules ask for (Dec 29, 2026)

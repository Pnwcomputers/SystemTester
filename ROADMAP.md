# Roadmap

SystemTester is a portable PowerShell toolkit that repair technicians run from a USB drive to test a Windows PC and hand over a readable report.

Last checked against the code: Dec 29, 2026. The next steps, in order, are in [TODO.md](TODO.md).

## Where it stands

**Works, with proof:**

- Report, extra tools, offline and toolkit fixture tests pass in Windows PowerShell 5.1 and PowerShell 7 ([reporting regression](https://github.com/Pnwcomputers/SystemTester/actions/workflows/reporting-regression.yml?query=branch%3Amain), last run on `main` Dec 26, 2026, commit `e55f9c8`).
- The launcher starts, exits cleanly and gives up when nobody answers it ([batch file check](https://github.com/Pnwcomputers/SystemTester/actions/workflows/batch-lint.yml)).

These tests use saved samples and stand-ins. They don't test a PC.

**Not proven yet:**

- The version 3.3 extra tools (CrystalDiskInfo, BlueScreenView, Prime95 and others) run from this toolkit on a real PC. No dated bench record is in the repository.
- Reports from PCs with more than one graphics card, and from Windows in other languages.
- Several report conclusions are wrong in cases the tests don't cover. They come first in the to-do list.

## Milestones

### M1: The report can be trusted

A technician can act on the summary without checking it against the detailed report first.

- **Status:** in progress (ST-04 is done)
- **Done when:** ST-01 to ST-07 are done, each with a test that fails on the old behavior.

### M2: Proven on real PCs

The current version has dated results from Jon's bench.

- **Status:** not started
- **Done when:** a dated record in `docs/` lists the PCs, the version and the result of a full run, including the extra tools.

### M3: Run only what the job needs

A technician can leave out slow or unwanted tests from the command line.

- **Status:** not started (`-SkipNetwork` is proposed in [#44](https://github.com/Pnwcomputers/SystemTester/issues/44))
- **Done when:** `-SkipNetwork` and `-SkipCPU` work with `-AutoRun`, and the report says what was skipped.

### M4: Before and after

Two reports from the same PC can be compared, so a repair can be shown to have helped.

- **Status:** in progress (`Compare-SystemTesterReports.ps1` compares check results; [#45](https://github.com/Pnwcomputers/SystemTester/pull/45))
- **Done when:** reports from any PC can be compared, and the comparison covers more than pass or fail.

## Later

Ideas with no order yet. Nobody starts these until they move into a milestone.

- HTML report with charts and graphs; a plain HTML table already ships with `-ExportStructured` (README roadmap)
- Memory leak detection (README roadmap)
- Audio device testing (README roadmap)
- Intel Arc graphics cards; only NVIDIA and AMD have their own code today (README roadmap)
- Other languages (README roadmap)
- Collecting reports from many PCs in one place; saving to a network folder with `-ReportDir` already works (README roadmap)

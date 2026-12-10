# Toolkit case and offline evidence validation

Local validation on December 10, 2026:

| Suite | Windows PowerShell 5.1.26100.5514 | PowerShell 7.6.9 |
| --- | --- | --- |
| `tests/reporting.Tests.ps1` | 41 assertions passed | 41 assertions passed |
| `tests/offline.Tests.ps1` | 23 assertions passed | 23 assertions passed |
| `toolkit/Test-PnwcToolkit.ps1` | 26 checks passed | 26 checks passed |

The reporting suite uses ordinary disposable files, a harmless command
interpreter fixture and startup/report collision failures. The offline
suite uses generated folders and a disposable junction; EFS attributes,
BitLocker CIM status methods and event records are mocked. Direct Recovery
entry is exercised with all machine providers mocked as unavailable, plus
a missing-helper setup failure that records a failed case stage. Tests use
long temporary paths because the shared case contract refuses short aliases.

No customer data, offline Windows installation, physical drive, ACL repair,
BitLocker unlock, EFS decryption, real event log, ADK image build or WinPE
boot was exercised. Event parsing and filesystem reads have record/entry
bounds but no strict wall-clock deadline. Reparse checks do not protect
against hostile concurrent path replacement. Driver metadata is not package
validation; dump metadata is not crash analysis; the limited EFS attribute
sample cannot establish absence of encrypted files.

The existing PowerShell 7 invalid-executable fixture could enter an
interactive Windows handler. The suite now simulates an executable that
disappears after preflight, preserving coverage of startup failure and stale
native exit-code handling without invoking an invalid executable.

BitLocker status queries follow Microsoft's read-only provider methods:
[GetProtectionStatus](https://learn.microsoft.com/en-us/windows/win32/secprov/getprotectionstatus-win32-encryptablevolume),
[GetConversionStatus](https://learn.microsoft.com/en-us/windows/win32/secprov/getconversionstatus-win32-encryptablevolume),
and [GetLockStatus](https://learn.microsoft.com/en-us/windows/win32/secprov/getlockstatus-win32-encryptablevolume).

These fixture results establish exercised behavior only. They do not
establish physical WinPE compatibility or production readiness.

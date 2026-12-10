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

### Recovery Edition 1.2.0 crash and boot evidence

The offline suite adds generated dump files whose headers are written byte by
byte (64-bit, 32-bit, user-mode `MDMP` and a 20-byte truncated header), a
generated UTF-16LE Startup Repair log larger than the tail bound, a BOM-less
UTF-8 log, generated servicing markers and a mocked event provider that records
the fixed crash/storage XPath and simulates a rejected query. The header
offsets follow the public `DUMP_HEADER64`/`DUMP_HEADER32` layouts. No real
crash dump, Startup Repair log or event log was read, and the XPath selection
has not been run against a real offline System log: a query the provider
rejects is reported as `Unavailable`. On this revision's GitHub Windows CI,
`tests/offline.Tests.ps1` passed 39 assertions (23 earlier plus 16 new) under
both Windows PowerShell 5.1 and PowerShell 7. That is a hosted runner, not a
physical machine or WinPE.

BitLocker status queries follow Microsoft's read-only provider methods:
[GetProtectionStatus](https://learn.microsoft.com/en-us/windows/win32/secprov/getprotectionstatus-win32-encryptablevolume),
[GetConversionStatus](https://learn.microsoft.com/en-us/windows/win32/secprov/getconversionstatus-win32-encryptablevolume),
and [GetLockStatus](https://learn.microsoft.com/en-us/windows/win32/secprov/getlockstatus-win32-encryptablevolume).

These fixture results establish exercised behavior only. They do not
establish physical WinPE compatibility or production readiness.

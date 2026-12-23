<#
.SYNOPSIS
Compare execution statuses in two explicitly selected full-Windows SystemTester JSON reports.
.DESCRIPTION
Reads schema-v1 -ExportStructured JSON files only. Outputs JSON to stdout.
Does not run diagnostics, modify reports, infer machine identity, or judge hardware health.
.PARAMETER Baseline
Path to the earlier report.
.PARAMETER Current
Path to the later report from the same technician-selected case and comparable test scope.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Baseline,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Current
)

$ErrorActionPreference = 'Stop'

function Test-ReportInteger {
    param($Value)
    return ($Value -is [int] -or $Value -is [long])
}

function Test-ReportLabel {
    param($Value)
    return ($Value -is [string] -and -not [string]::IsNullOrWhiteSpace($Value) -and $Value -notmatch '[\x00-\x1f\x7f]')
}

function Read-CheckIndex {
    param([string]$Path, [string]$Role)
    try {
        $file = Get-Item -LiteralPath $Path
        if ($file -isnot [System.IO.FileInfo] -or $file.Extension -ne '.json' -or $file.Length -gt 16MB) {
            throw 'Expected a JSON file of at most 16 MiB.'
        }
        $raw = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw) -or -not $raw.TrimStart().StartsWith('{')) { throw 'Expected a JSON object.' }
        $report = $raw | ConvertFrom-Json
    } catch {
        throw "$Role report is unreadable or is not a supported JSON file."
    }
    if ($report -isnot [pscustomobject] -or -not (Test-ReportInteger $report.SchemaVersion) -or
        $report.SchemaVersion -ne 1 -or $report.Environment -isnot [string] -or $report.Environment -cne 'Full Windows' -or
        -not (Test-ReportLabel $report.RunId) -or $report.Checks -isnot [array] -or
        $report.Checks.Count -eq 0) {
        throw "$Role report must be a nonempty schema-v1 Full Windows structured report."
    }
    $index = [System.Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($check in $report.Checks) {
        if ($check -isnot [pscustomobject] -or -not (Test-ReportInteger $check.SchemaVersion) -or
            $check.SchemaVersion -ne 1 -or -not (Test-ReportLabel $check.RunId) -or $check.RunId -cne $report.RunId -or
            -not (Test-ReportLabel $check.Tool) -or -not (Test-ReportLabel $check.Description) -or
            $check.Status -isnot [string] -or $check.Status -cnotin @('SUCCESS','FAILED','SKIPPED') -or
            $null -eq $check.PSObject.Properties['NativeExitCode'] -or
            ($null -ne $check.NativeExitCode -and -not (Test-ReportInteger $check.NativeExitCode))) {
            throw "$Role report contains a malformed or unsupported check."
        }
        # Exact exported Tool + Description pair; length prefix makes adjacent labels unambiguous.
        $key = '{0}:{1}{2}' -f $check.Tool.Length, $check.Tool, $check.Description
        if ($index.ContainsKey($key)) {
            throw "$Role report has repeated check identities; use two reports without repeated Tool/Description pairs."
        }
        $index.Add($key, $check)
    }
    return [pscustomobject]@{ RunId = $report.RunId; Index = $index }
}

try {
    $before = Read-CheckIndex -Path $Baseline -Role 'Baseline'
    $after = Read-CheckIndex -Path $Current -Role 'Current'
    if ($before.RunId -ceq $after.RunId) {
        throw 'Select two distinct report runs.'
    }
    $keys = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $keys.UnionWith($before.Index.Keys)
    $keys.UnionWith($after.Index.Keys)
    [string[]]$orderedKeys = @($keys)
    [Array]::Sort($orderedKeys, [StringComparer]::Ordinal)
    $counts = [ordered]@{ Unchanged = 0; Changed = 0; BaselineOnly = 0; CurrentOnly = 0 }
    $rows = @(foreach ($key in $orderedKeys) {
        $old = $new = $null
        if ($before.Index.ContainsKey($key)) { $old = $before.Index[$key] }
        if ($after.Index.ContainsKey($key)) { $new = $after.Index[$key] }
        $label = if ($null -eq $old) { $new } else { $old }
        $change = if ($null -eq $old) { 'CurrentOnly' }
            elseif ($null -eq $new) { 'BaselineOnly' }
            elseif ($old.Status -cne $new.Status -or $old.NativeExitCode -ne $new.NativeExitCode) { 'Changed' }
            else { 'Unchanged' }
        $counts[$change]++
        [pscustomobject][ordered]@{
            Tool = $label.Tool
            Description = $label.Description
            Change = $change
            BaselineStatus = if ($null -eq $old) { 'NOT_RECORDED' } else { $old.Status }
            CurrentStatus = if ($null -eq $new) { 'NOT_RECORDED' } else { $new.Status }
            BaselineNativeExitCode = if ($null -ne $old) { $old.NativeExitCode } else { $null }
            CurrentNativeExitCode = if ($null -ne $new) { $new.NativeExitCode } else { $null }
        }
    })
    [pscustomobject][ordered]@{
        ComparisonSchemaVersion = 1
        Meaning = 'Execution-status comparison only; not a health verdict or machine identity check.'
        BaselineChecks = $before.Index.Count
        CurrentChecks = $after.Index.Count
        Counts = [pscustomobject]$counts
        Checks = $rows
    } | ConvertTo-Json -Depth 5
} catch {
    Write-Error -Message $_.Exception.Message -ErrorAction Continue
    exit 1
}
exit 0

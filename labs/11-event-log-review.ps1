#Requires -RunAsAdministrator
<#
.SYNOPSIS
Review recent System and Application errors and save a local report.
.DESCRIPTION
This is read-only apart from writing a report under C:\Lab\evidence.
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 168)]
    [int]$Hours = 24,
    [string]$Path = 'C:\Lab\evidence'
)
$ErrorActionPreference = 'Stop'

$Filter = @{
    LogName   = @('System', 'Application')
    StartTime = (Get-Date).AddHours(-$Hours)
    Level     = @(1, 2)
}
$Events = @(Get-WinEvent -FilterHashtable $Filter -MaxEvents 500 -ErrorAction SilentlyContinue |
    Select-Object TimeCreated, LogName, Id, LevelDisplayName, ProviderName, Message)

New-Item -ItemType Directory -Path $Path -Force | Out-Null
$ReportPath = Join-Path $Path "$($env:COMPUTERNAME)-events.json"
$Events | ConvertTo-Json -Depth 3 | Set-Content -Path $ReportPath -Encoding utf8

if ($Events.Count -eq 0) {
    Write-Output "No matching errors in the last $Hours hours."
}
else {
    $Events | Select-Object TimeCreated, LogName, Id, LevelDisplayName, ProviderName |
        Format-Table -AutoSize -Wrap
}

Write-Output "Saved $($Events.Count) event(s) to $ReportPath. Review messages for private details before sharing."

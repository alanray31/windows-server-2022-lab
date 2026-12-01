#Requires -RunAsAdministrator
<#
.SYNOPSIS
Chapter 12: save a server inventory report with PowerShell. Run this on either server.
.DESCRIPTION
The report contains no passwords. Check it for private details before sharing it.
#>
[CmdletBinding()]
param([string]$Path = 'C:\Lab\evidence')
$ErrorActionPreference = 'Stop'

New-Item -ItemType Directory -Path $Path -Force | Out-Null
$Os = Get-CimInstance Win32_OperatingSystem
$Computer = Get-CimInstance Win32_ComputerSystem
$Disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"

$Report = [pscustomobject]@{
    Collected    = Get-Date -Format o
    Computer     = $env:COMPUTERNAME
    Domain       = $Computer.Domain
    System       = $Os.Caption
    Build        = $Os.BuildNumber
    Installation = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').InstallationType
    MemoryGB     = [math]::Round($Computer.TotalPhysicalMemory / 1GB, 1)
    FreeDiskGB   = [math]::Round($Disk.FreeSpace / 1GB, 1)
    LastStart    = $Os.LastBootUpTime.ToString('o')
    Roles        = @((Get-WindowsFeature | Where-Object { $_.Installed -and $_.FeatureType -eq 'Role' }).Name)
}

$File = Join-Path $Path "$($env:COMPUTERNAME)-inventory.json"
$Report | ConvertTo-Json | Set-Content -Path $File -Encoding utf8
$Report
Write-Output "Saved to $File"

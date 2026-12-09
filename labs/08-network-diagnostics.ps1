#Requires -RunAsAdministrator
<#
.SYNOPSIS
Collect and test basic network and domain connectivity on DC01 or MEMBER01.
.DESCRIPTION
Writes a local JSON report. It does not change network settings or firewall rules.
#>
[CmdletBinding()]
param([string]$Path = 'C:\Lab\evidence')
$ErrorActionPreference = 'Stop'

$Computer = Get-CimInstance Win32_ComputerSystem
if (-not $Computer.PartOfDomain) {
    throw 'Run this diagnostic on DC01 or a domain-joined member server.'
}

$Domain = $Computer.Domain
$DomainController = "dc01.$Domain"
$Results = [System.Collections.Generic.List[object]]::new()

function Add-Check {
    param([string]$Name, [bool]$Passed, [string]$Detail)
    $Results.Add([pscustomobject]@{
        Check  = $Name
        Result = if ($Passed) { 'PASS' } else { 'FAIL' }
        Detail = $Detail
    })
}

try {
    $Records = Resolve-DnsName "_ldap._tcp.dc._msdcs.$Domain" -Type SRV -DnsOnly
    Add-Check -Name 'Active Directory SRV lookup' -Passed $true `
        -Detail (($Records.NameTarget | Sort-Object -Unique) -join ', ')
}
catch {
    Add-Check -Name 'Active Directory SRV lookup' -Passed $false -Detail $_.Exception.Message
}

try {
    $Address = Resolve-DnsName $DomainController -Type A -DnsOnly |
        Select-Object -First 1 -ExpandProperty IPAddress
    Add-Check -Name 'Domain controller A record' -Passed $true -Detail $Address
}
catch {
    Add-Check -Name 'Domain controller A record' -Passed $false -Detail $_.Exception.Message
}

foreach ($Port in 53, 88, 389, 445) {
    $Open = Test-NetConnection -ComputerName $DomainController -Port $Port `
        -InformationLevel Quiet -WarningAction SilentlyContinue
    Add-Check -Name "DC01 TCP $Port" -Passed $Open `
        -Detail $(if ($Open) { 'Reachable' } else { 'Not reachable' })
}

$Report = [pscustomobject]@{
    Collected     = Get-Date -Format o
    Computer      = $env:COMPUTERNAME
    Domain        = $Domain
    IPv4          = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike '169.254.*' } |
        Select-Object InterfaceAlias, IPAddress, PrefixLength)
    DnsServers    = @(Get-DnsClientServerAddress -AddressFamily IPv4 |
        Select-Object InterfaceAlias, ServerAddresses)
    Checks        = @($Results)
}

New-Item -ItemType Directory -Path $Path -Force | Out-Null
$ReportPath = Join-Path $Path "$($env:COMPUTERNAME)-network.json"
$Report | ConvertTo-Json -Depth 5 | Set-Content -Path $ReportPath -Encoding utf8
$Results | Format-Table -AutoSize -Wrap
Write-Output "Saved $ReportPath"

if ($Results.Result -contains 'FAIL') { exit 1 }

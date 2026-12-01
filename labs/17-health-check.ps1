#Requires -RunAsAdministrator
<#
.SYNOPSIS
Chapter 17: check that the lab works. This changes nothing. Run it on either server.
.DESCRIPTION
Exits with code 1 if any check fails.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$Results = [System.Collections.Generic.List[object]]::new()

function Test-Item {
    param([string]$Name, [scriptblock]$Check)
    try {
        $Passed = [bool](& $Check)
        $Detail = ''
    }
    catch {
        $Passed = $false
        $Detail = $_.Exception.Message
    }
    $Results.Add([pscustomobject]@{ Check = $Name; Result = if ($Passed) { 'PASS' } else { 'FAIL' }; Detail = $Detail })
}

$Computer = Get-CimInstance Win32_ComputerSystem
$IsDomainController = $Computer.DomainRole -ge 4

Test-Item 'Server setup finished' { Test-Path 'C:\Lab\setup-complete.txt' }
Test-Item 'Windows Server 2022' { (Get-CimInstance Win32_OperatingSystem).Caption -like '*Server 2022*' }
Test-Item 'Joined to the domain' { $Computer.PartOfDomain }
Test-Item 'Domain DNS works' { Resolve-DnsName "_ldap._tcp.dc._msdcs.$($Computer.Domain)" -Type SRV -DnsOnly }
Test-Item 'Internet DNS works' { Resolve-DnsName 'aws.amazon.com' -DnsOnly }
Test-Item 'Systems Manager agent is running' { (Get-Service AmazonSSMAgent).Status -eq 'Running' }

if ($IsDomainController) {
    foreach ($Name in 'NTDS', 'DNS', 'Netlogon', 'Kdc', 'ADWS') {
        Test-Item "$Name service is running" { (Get-Service $Name).Status -eq 'Running' }
    }
    Test-Item 'SYSVOL and NETLOGON are shared' { @(Get-SmbShare -Name SYSVOL, NETLOGON).Count -eq 2 }
}
else {
    Test-Item 'Domain trust works' { Test-ComputerSecureChannel }
}

$Results | Format-Table -AutoSize -Wrap
if ($Results.Result -contains 'FAIL') { exit 1 }

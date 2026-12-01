#Requires -RunAsAdministrator
<#
.SYNOPSIS
Chapter 7: install an enterprise root certificate authority. Sign in to DC01 as the domain Administrator.
.DESCRIPTION
This is for the lab only. In production, keep the root authority offline and do not install a
certificate authority on a domain controller. DC01 cannot be renamed or demoted afterward
unless the certificate authority is removed first.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param()
$ErrorActionPreference = 'Stop'

if (-not (Get-WindowsFeature ADCS-Cert-Authority).Installed -and
    $PSCmdlet.ShouldProcess('AD CS', 'Install certificate authority role')) {
    Install-WindowsFeature ADCS-Cert-Authority -IncludeManagementTools | Out-Null
}

$Configured = Test-Path 'HKLM:\SYSTEM\CurrentControlSet\Services\CertSvc\Configuration\*'
if ((Get-WindowsFeature ADCS-Cert-Authority).Installed -and -not $Configured -and
    $PSCmdlet.ShouldProcess('Lab-Root-CA', 'Configure enterprise root CA')) {
    $Ca = @{
        CAType              = 'EnterpriseRootCa'
        CACommonName        = 'Lab-Root-CA'
        KeyLength           = 4096
        HashAlgorithmName   = 'SHA256'
        CryptoProviderName  = 'RSA#Microsoft Software Key Storage Provider'
        ValidityPeriod      = 'Years'
        ValidityPeriodUnits = 5
        Force               = $true
    }
    Install-AdcsCertificationAuthority @Ca | Out-Null
}

Get-Service CertSvc -ErrorAction SilentlyContinue | Select-Object Name, Status
Get-ChildItem Cert:\LocalMachine\Root | Where-Object Subject -Like '*Lab-Root-CA*' |
    Select-Object Subject, NotAfter, Thumbprint

#Requires -RunAsAdministrator
<#
.SYNOPSIS
Chapter 10: apply and check a few basic security settings. Run this on either server.
.DESCRIPTION
This is a small exercise, not a full security baseline. It does not open or close any ports.
#>
[CmdletBinding(SupportsShouldProcess)]
param()
$ErrorActionPreference = 'Stop'

if ($PSCmdlet.ShouldProcess('Windows Firewall', 'Turn on every profile')) {
    Set-NetFirewallProfile -Profile Domain, Private, Public -Enabled True
}

if ((Get-SmbServerConfiguration).EnableSMB1Protocol -and $PSCmdlet.ShouldProcess('SMB 1', 'Turn off')) {
    Set-SmbServerConfiguration -EnableSMB1Protocol $false -Force
}

if ($PSCmdlet.ShouldProcess('SMB signing', 'Require')) {
    Set-SmbServerConfiguration -RequireSecuritySignature $true -Force
}

# The subcategory ID works in every Windows language. This one is Logon.
if ($PSCmdlet.ShouldProcess('Logon events', 'Audit successes and failures')) {
    auditpol.exe /set '/subcategory:{0CCE9215-69AE-11D9-BED3-505054503030}' /success:enable /failure:enable | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not change the audit policy.' }
}

Get-NetFirewallProfile | Select-Object Name, Enabled
Get-SmbServerConfiguration | Select-Object EnableSMB1Protocol, RequireSecuritySignature
auditpol.exe /get '/subcategory:{0CCE9215-69AE-11D9-BED3-505054503030}'

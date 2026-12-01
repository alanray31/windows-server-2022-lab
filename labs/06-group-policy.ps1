#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory, GroupPolicy
<#
.SYNOPSIS
Chapter 6: create a Group Policy and link it to the Lab OU. Run this on DC01 after 04-active-directory.ps1.
.DESCRIPTION
The policy turns on PowerShell script block logging. It affects only computers in the Lab OU.
To test it, move MEMBER01 to the Servers OU under Lab, then run "gpupdate /force" on MEMBER01.
#>
[CmdletBinding(SupportsShouldProcess)]
param()
$ErrorActionPreference = 'Stop'

$Name = 'Lab - PowerShell logging'
$Target = "OU=Lab,$((Get-ADDomain).DistinguishedName)"
if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$Target'")) {
    throw 'Run 04-active-directory.ps1 first.'
}

if (-not (Get-GPO -Name $Name -ErrorAction SilentlyContinue) -and $PSCmdlet.ShouldProcess($Name, 'Create policy')) {
    New-GPO -Name $Name -Comment 'Course exercise for chapter 6' | Out-Null
}

if (Get-GPO -Name $Name -ErrorAction SilentlyContinue) {
    if ($PSCmdlet.ShouldProcess($Name, 'Turn on script block logging')) {
        $Setting = @{
            Name      = $Name
            Key       = 'HKLM\Software\Policies\Microsoft\Windows\PowerShell\ScriptBlockLogging'
            ValueName = 'EnableScriptBlockLogging'
            Type      = 'DWord'
            Value     = 1
        }
        Set-GPRegistryValue @Setting | Out-Null
    }

    $Linked = (Get-GPInheritance -Target $Target).GpoLinks.DisplayName -contains $Name
    if (-not $Linked -and $PSCmdlet.ShouldProcess($Target, "Link $Name")) {
        New-GPLink -Name $Name -Target $Target -LinkEnabled Yes | Out-Null
    }
}

(Get-GPInheritance -Target $Target).GpoLinks | Select-Object DisplayName, Enabled, Target

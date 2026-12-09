#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
Chapter 4: create organizational units, groups and practice users. Run this on DC01.
.DESCRIPTION
Practice users are disabled and have no password. Anything that already exists is left alone.
#>
[CmdletBinding(SupportsShouldProcess)]
param()
$ErrorActionPreference = 'Stop'

$DomainDn = (Get-ADDomain).DistinguishedName
$LabDn = "OU=Lab,$DomainDn"

function Add-LabOu {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Name, [string]$Path)
    if (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq 'OU=$Name,$Path'") { return }
    if ($PSCmdlet.ShouldProcess("OU=$Name,$Path", 'Create organizational unit')) {
        New-ADOrganizationalUnit -Name $Name -Path $Path -ProtectedFromAccidentalDeletion $true
    }
}

Add-LabOu -Name 'Lab' -Path $DomainDn
foreach ($Name in 'Users', 'Groups', 'Servers') { Add-LabOu -Name $Name -Path $LabDn }

foreach ($Group in 'Lab-IT', 'Lab-Sales') {
    if (-not (Get-ADGroup -Filter "Name -eq '$Group'") -and $PSCmdlet.ShouldProcess($Group, 'Create group')) {
        New-ADGroup -Name $Group -GroupScope Global -GroupCategory Security -Path "OU=Groups,$LabDn"
    }
}

$Users = @(
    @{ Sam = 'lab.admin'; Given = 'Lab'; Surname = 'Admin'; Group = 'Lab-IT' }
    @{ Sam = 'lab.sales'; Given = 'Lab'; Surname = 'Sales'; Group = 'Lab-Sales' }
)

foreach ($User in $Users) {
    $Sam = $User.Sam
    if (-not (Get-ADUser -Filter "SamAccountName -eq '$Sam'") -and
        $PSCmdlet.ShouldProcess($Sam, 'Create disabled user')) {
        $NewUser = @{
            Name           = "$($User.Given) $($User.Surname)"
            GivenName      = $User.Given
            Surname        = $User.Surname
            SamAccountName = $Sam
            Path           = "OU=Users,$LabDn"
            Enabled        = $false
        }
        New-ADUser @NewUser
    }
    $Account = Get-ADUser -Filter "SamAccountName -eq '$Sam'"
    if ($Account -and (Get-ADGroupMember $User.Group).SamAccountName -notcontains $Sam -and
        $PSCmdlet.ShouldProcess($User.Group, "Add $Sam")) {
        Add-ADGroupMember -Identity $User.Group -Members $Account
    }
}

if (-not $WhatIfPreference) {
    Get-ADObject -SearchBase $LabDn -Filter * | Select-Object Name, ObjectClass, DistinguishedName
}

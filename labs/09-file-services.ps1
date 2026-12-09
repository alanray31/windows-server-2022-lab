#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory, SmbShare
<#
.SYNOPSIS
Create a restricted practice SMB share on DC01.
.DESCRIPTION
Run 04-active-directory.ps1 first. The share is confined to C:\Lab and can be previewed with -WhatIf.
This is a lab exercise, not a production file-server design.
#>
[CmdletBinding(SupportsShouldProcess)]
param()
$ErrorActionPreference = 'Stop'

if ((Get-CimInstance Win32_ComputerSystem).DomainRole -lt 4) {
    throw 'Run this practice exercise on DC01.'
}

foreach ($Group in 'Lab-Sales', 'Lab-IT') {
    Get-ADGroup -Identity $Group -ErrorAction Stop | Out-Null
}

$Domain = (Get-ADDomain).NetBIOSName
$ShareName = 'LabSales'
$SharePath = 'C:\Lab\Shares\Sales'
$SalesAccount = "${Domain}\Lab-Sales"
$ItAccount = "${Domain}\Lab-IT"

if (-not (Test-Path $SharePath) -and $PSCmdlet.ShouldProcess($SharePath, 'Create practice folder')) {
    New-Item -ItemType Directory -Path $SharePath -Force | Out-Null
}

if ((Test-Path $SharePath) -and $PSCmdlet.ShouldProcess($SharePath, 'Set practice NTFS permissions')) {
    & icacls.exe $SharePath /inheritance:r /grant:r `
        '*S-1-5-18:(OI)(CI)F' `
        '*S-1-5-32-544:(OI)(CI)F' `
        "${SalesAccount}:(OI)(CI)M" `
        "${ItAccount}:(OI)(CI)RX" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not set the practice folder permissions.' }
}

$Share = Get-SmbShare -Name $ShareName -ErrorAction SilentlyContinue
if ($Share -and $Share.Path -ne $SharePath) {
    throw "The $ShareName share already exists at a different path. Nothing was changed."
}

if (-not $Share -and ($WhatIfPreference -or (Test-Path $SharePath)) -and
    $PSCmdlet.ShouldProcess($SharePath, "Create $ShareName SMB share")) {
    New-SmbShare -Name $ShareName -Path $SharePath `
        -FullAccess 'BUILTIN\Administrators' `
        -ChangeAccess $SalesAccount `
        -ReadAccess $ItAccount | Out-Null
}

$Share = Get-SmbShare -Name $ShareName -ErrorAction SilentlyContinue
if ($Share) {
    $CurrentAccess = @(Get-SmbShareAccess -Name $ShareName)
    if ($CurrentAccess.AccountName -notcontains $SalesAccount -and
        $PSCmdlet.ShouldProcess($SalesAccount, "Grant change access to $ShareName")) {
        Grant-SmbShareAccess -Name $ShareName -AccountName $SalesAccount `
            -AccessRight Change -Force | Out-Null
    }
    if ($CurrentAccess.AccountName -notcontains $ItAccount -and
        $PSCmdlet.ShouldProcess($ItAccount, "Grant read access to $ShareName")) {
        Grant-SmbShareAccess -Name $ShareName -AccountName $ItAccount `
            -AccessRight Read -Force | Out-Null
    }
    Get-SmbShare -Name $ShareName | Select-Object Name, Path, Description
    Get-SmbShareAccess -Name $ShareName | Select-Object Name, AccountName, AccessControlType, AccessRight
}
elseif (-not $WhatIfPreference) {
    throw 'The practice share was not created.'
}

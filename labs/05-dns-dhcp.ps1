#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory, DnsServer
<#
.SYNOPSIS
Chapter 5: add DNS records and a practice DHCP scope. Run this on DC01.
.DESCRIPTION
AWS handles DHCP in a VPC. The practice scope is inactive, uses a range outside the default lab
network, and is not authorized in Active Directory, so it never gives out an address.
#>
[CmdletBinding(SupportsShouldProcess)]
param()
$ErrorActionPreference = 'Stop'

$Domain = (Get-ADDomain).DNSRoot
$DcIp = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object PrefixOrigin -EQ 'Dhcp' | Select-Object -First 1).IPAddress
if (-not $DcIp) { throw 'Could not find the address AWS assigned to DC01.' }
$Octets = $DcIp.Split('.')
$ReverseZone = '{0}.{1}.{2}.in-addr.arpa' -f $Octets[2], $Octets[1], $Octets[0]

if (-not (Get-DnsServerZone -Name $ReverseZone -ErrorAction SilentlyContinue) -and
    $PSCmdlet.ShouldProcess($ReverseZone, 'Create reverse lookup zone')) {
    Add-DnsServerPrimaryZone -NetworkId "$($Octets[0..2] -join '.').0/24" -ReplicationScope Domain -DynamicUpdate Secure
}

if (-not (Get-DnsServerResourceRecord -ZoneName $ReverseZone -Name $Octets[3] -RRType Ptr -ErrorAction SilentlyContinue) -and
    $PSCmdlet.ShouldProcess($DcIp, 'Create PTR record')) {
    Add-DnsServerResourceRecordPtr -ZoneName $ReverseZone -Name $Octets[3] -PtrDomainName "dc01.$Domain"
}

if (-not (Get-DnsServerResourceRecord -ZoneName $Domain -Name 'directory' -RRType CName -ErrorAction SilentlyContinue) -and
    $PSCmdlet.ShouldProcess("directory.$Domain", 'Create CNAME record')) {
    Add-DnsServerResourceRecordCName -ZoneName $Domain -Name 'directory' -HostNameAlias "dc01.$Domain"
}

if (-not (Get-WindowsFeature DHCP).Installed -and $PSCmdlet.ShouldProcess('DHCP', 'Install role')) {
    Install-WindowsFeature DHCP -IncludeManagementTools | Out-Null
}

if ((Get-WindowsFeature DHCP).Installed) {
    if (-not (Get-DhcpServerv4Scope -ScopeId 192.168.50.0 -ErrorAction SilentlyContinue) -and
        $PSCmdlet.ShouldProcess('192.168.50.0/24', 'Create inactive practice scope')) {
        $Scope = @{
            Name       = 'Lab practice (inactive)'
            StartRange = '192.168.50.100'
            EndRange   = '192.168.50.150'
            SubnetMask = '255.255.255.0'
            State      = 'InActive'
        }
        Add-DhcpServerv4Scope @Scope
    }
}

if (-not $WhatIfPreference) {
    Resolve-DnsName "directory.$Domain" -Server localhost
    Resolve-DnsName $DcIp -Server localhost
    Get-DhcpServerv4Scope | Select-Object ScopeId, Name, State
}

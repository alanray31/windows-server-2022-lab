# Connects the saved data disk as drive S. It formats only a completely blank disk and never
# erases existing data.
param([Parameter(Mandatory)][string]$VolumeId)
$ErrorActionPreference = 'Stop'

# Windows shows the AWS volume ID, without the hyphen, as the start of the disk's serial number.
$Serial = $VolumeId.Replace('-', '')
$Disk = $null

# Terraform connects the disk after the server starts.
for ($Attempt = 1; $Attempt -le 90 -and -not $Disk; $Attempt++) {
    $Disk = Get-Disk | Where-Object { $_.SerialNumber -and $_.SerialNumber.Replace('-', '').StartsWith($Serial) }
    if (-not $Disk) {
        Start-Sleep -Seconds 10
        Update-HostStorageCache
    }
}
if (@($Disk).Count -ne 1) { throw "Expected 1 data disk with ID $VolumeId, but found $(@($Disk).Count)." }
if ($Disk.IsBoot -or $Disk.IsSystem) { throw 'The data disk cannot be the Windows disk.' }

$Number = $Disk.Number
if ($Disk.IsOffline) { Set-Disk -Number $Number -IsOffline $false }
if ($Disk.IsReadOnly) { Set-Disk -Number $Number -IsReadOnly $false }
$Disk = Get-Disk -Number $Number

if ($Disk.PartitionStyle -eq 'RAW') {
    if ($Disk.NumberOfPartitions -ne 0) { throw 'The data disk is not blank. Nothing was changed.' }
    Write-Output 'The data disk is blank. Formatting it for the first time.'
    Initialize-Disk -Number $Number -PartitionStyle GPT
    New-Partition -DiskNumber $Number -UseMaximumSize |
        Format-Volume -FileSystem NTFS -NewFileSystemLabel 'LabSiteData' -Confirm:$false | Out-Null
}

$Partition = @(Get-Partition -DiskNumber $Number | Where-Object Type -EQ 'Basic')
if ($Partition.Count -ne 1) { throw "Expected 1 data partition, but found $($Partition.Count). Nothing was erased." }

$Volume = $Partition[0] | Get-Volume
if ($Volume.FileSystem -ne 'NTFS' -or $Volume.FileSystemLabel -ne 'LabSiteData') {
    throw 'The data disk was not set up by this lab. Nothing was erased.'
}
if ($Partition[0].DriveLetter -ne 'S') {
    Set-Partition -DiskNumber $Number -PartitionNumber $Partition[0].PartitionNumber -NewDriveLetter S
}

New-Item -ItemType Directory -Path 'S:\data' -Force | Out-Null
Write-Output 'The data disk is ready.'

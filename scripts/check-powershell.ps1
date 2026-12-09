# Checks the syntax of every PowerShell script, including the Terraform templates, then runs
# PSScriptAnalyzer. It never runs the scripts it checks.
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$Failed = $false
$Files = @(Get-ChildItem (Join-Path $Root 'labs') -Filter *.ps1) +
    @(Get-ChildItem $PSScriptRoot -Filter *.ps1) +
    @(Get-ChildItem (Join-Path $Root 'site/setup') -Filter *.ps1) +
    @(Get-ChildItem $Root -Filter *.ps1.tftpl)

if ($Files.Count -lt 12) { throw 'Some scripts are missing.' }

foreach ($File in $Files) {
    $Text = Get-Content $File.FullName -Raw
    if ($File.Name -like '*.tftpl') {
        # Keep only the PowerShell, and replace each Terraform value with sample text.
        if ($Text -notmatch '(?s)<powershell>(.*)</powershell>') { throw "$($File.Name) has no PowerShell block." }
        $Text = $Matches[1] -replace '(?m)^%\{.*$', '' -replace '\$\{[a-z0-9_]+\}', 'sample'
    }

    $Tokens = $null
    $ParseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$Tokens, [ref]$ParseErrors) | Out-Null
    $Issues = @($ParseErrors | ForEach-Object { "line $($_.Extent.StartLineNumber): $($_.Message)" })

    # Setup reads each password from encrypted storage. Windows needs it as a SecureString.
    $Analysis = Invoke-ScriptAnalyzer -ScriptDefinition $Text -Severity Error, Warning -ExcludeRule @(
        'PSAvoidUsingConvertToSecureStringWithPlainText'
        'PSUseShouldProcessForStateChangingFunctions'
    )
    $Issues += @($Analysis | ForEach-Object { "line $($_.Line): $($_.RuleName): $($_.Message)" })

    if ($Issues) {
        $Failed = $true
        Write-Output "FAIL $($File.Name)"
        $Issues | ForEach-Object { Write-Output "  $_" }
    }
    else {
        Write-Output "ok   $($File.Name)"
    }
}

if ($Failed) { exit 1 }

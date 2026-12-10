# Runs every 2 minutes as SYSTEM (scheduled task LabSite-SendAlertMail).
# 1. Reads the public predictor feed and queues alerts for games that kick off in about an hour.
# 2. Sends waiting emails through Amazon SES using this server's own AWS role (no stored keys).
$ErrorActionPreference = 'Stop'
$php = 'C:\PHP\php.exe'
$tool = 'C:\LabSite\app\outbox.php'
$from = 'Be Fierce Alerts <alerts@be-fierce.com>'
$log = 'C:\LabSite\logs\send-mail.log'

function Write-Log([string]$text) {
    Add-Content -Path $log -Value ("{0:u} {1}" -f (Get-Date).ToUniversalTime(), $text)
}

try {
    $feed = Invoke-RestMethod -Uri 'https://be-fierce.com/nfl/data.json' -TimeoutSec 30 -UseBasicParsing
    $soon = @($feed.upcoming | Where-Object {
        $left = ([DateTime]::Parse($_.kickoff).ToUniversalTime() - (Get-Date).ToUniversalTime()).TotalMinutes
        $left -le 62 -and $left -ge 29
    })
    if ($soon.Count -gt 0) {
        $file = Join-Path $env:TEMP 'pregame.json'
        ConvertTo-Json -InputObject $soon -Depth 6 -Compress | Set-Content -Path $file -Encoding UTF8
        & $php $tool pregame $file | ForEach-Object { Write-Log "queued $_" }
        Remove-Item $file -ErrorAction SilentlyContinue
    }
} catch {
    Write-Log "feed check failed: $($_.Exception.Message)"
}

Import-Module AWSPowerShell
# Hold mail until AWS allows sending to any address; then follow the account's daily quota and rate.
$account = Get-SES2Account -Region us-east-1
if (-not $account.ProductionAccessEnabled -or -not $account.SendingEnabled) { exit 0 }
$daily = [int][Math]::Floor($account.SendQuota.Max24HourSend)
$pause = [int][Math]::Ceiling(1000 / [Math]::Max(1, $account.SendQuota.MaxSendRate))
$items = & $php $tool export $daily | ConvertFrom-Json
foreach ($item in @($items)) {
    try {
        Send-SES2Email -Region us-east-1 -FromEmailAddress $from `
            -Destination_ToAddress $item.to `
            -Subject_Data $item.subject -Subject_Charset 'UTF-8' `
            -Text_Data $item.body -Text_Charset 'UTF-8' | Out-Null
        & $php $tool done $item.id
        Start-Sleep -Milliseconds $pause
    } catch {
        $message = $_.Exception.Message
        & $php $tool fail $item.id $message.Substring(0, [Math]::Min(250, $message.Length))
        Write-Log "send failed for message $($item.id): $message"
    }
}

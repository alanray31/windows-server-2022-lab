# Recreate the lab and the PHP site from nothing

Follow these steps in order to rebuild the whole lab: the domain (DC01, MEMBER01) and the public PHP site
on WEB01, including the Be Fierce NFL Predictor alerts, the admin page and the alert email task.
[PHP-HOW-TO.md](PHP-HOW-TO.md) explains what the PHP code does.

> **This costs money.** Windows servers, disks, the fixed IP address and CloudFront are billed. Steps marked
> **(charges)** create billable resources. Read each plan before you type the confirmation word.

| Step | What | Time |
|---|---|---|
| 1 | Tools and sign-in | 10 min |
| 2 | Check the code without AWS | 5 min |
| 3 | Settings | 5 min |
| 4 | Remote Terraform state | 5 min |
| 5 | Database disk **(charges)** | 5 min |
| 6 | Build the lab **(charges)** | up to 60 min |
| 7 | Check the basic site | 5 min |
| 8 | Put the alerts and admin pages on WEB01 | 10 min |
| 9 | Allow WEB01 to send email | 10 min, plus AWS review time |
| 10 | Custom address `alerts.be-fierce.com` | 10 min, plus DNS time |
| 11 | Invite the admins | 5 min |
| 12 | Final checks | 10 min |

---

## 1. Tools and sign-in

Use macOS, Linux or WSL with:

- Terraform 1.11 or newer, Git, `curl`, Python 3, and PHP 8.1 or newer with SQLite (for the offline checks)
- The AWS CLI v2 and the
  [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)
- An RDP app, for signing in to DC01 and MEMBER01

Sign in with your approved, non-root AWS identity. Never use root credentials or root access keys. Then
confirm who you are and which account you're in **before anything else**:

```sh
export AWS_REGION=us-east-1
aws sts get-caller-identity --query '[Account,Arn]' --output text
```

Stop if the account or identity is not the one that owns this lab.

## 2. Check the code without AWS

These create nothing and cost nothing:

```sh
git clone https://github.com/alanray31/windows-server-2022-lab.git
cd windows-server-2022-lab
terraform init -backend=false && terraform validate && terraform test
terraform -chdir=data init -backend=false && terraform -chdir=data test
find site -name '*.php' -exec php -l {} +
python3 -m unittest discover -s tests -v
```

All tests should pass and none should be skipped. Then delete the `.terraform` folders this made, because
step 4 sets up the real backend:

```sh
rm -rf .terraform data/.terraform
```

## 3. Settings

```sh
cp terraform.tfvars.example terraform.tfvars
```

Edit `terraform.tfvars`. Leave `site_domain_name` and `site_certificate_arn` commented out for now; step 10
adds them. Never put passwords or keys in this file, and never commit it (Git ignores it).

Set `name_prefix`, `domain_name` and `member_server_edition` now. They can't be changed safely later.

## 4. Remote Terraform state

```sh
scripts/lab.sh state-init
```

It creates a private, encrypted, versioned S3 bucket named after your account and region, and writes the
backend settings. Check the account suffix before you confirm. If this lab's state already exists in that
bucket, it is reused: Terraform then knows about the existing resources and will not create duplicates.

## 5. Database disk (charges)

The votes, messages, alert sign-ups and admin accounts live on their own encrypted disk, with their own state.
Destroying the lab never deletes it.

```sh
scripts/lab.sh data-plan
scripts/lab.sh data-build     # type data-build after reading the plan
```

If the disk already exists from an earlier lab, the plan shows no changes and the old data comes back.

## 6. Build the lab (charges)

```sh
scripts/lab.sh plan
scripts/lab.sh build          # type build after reading the plan
```

The build waits up to 30 minutes for the PHP site, then prints its address. Meanwhile:

- **WEB01** installs IIS and CGI, downloads PHP and checks its SHA-256, installs the Visual C++ runtime after
  checking its signature, writes a locked-down `php.ini`, copies the 6 startup files to `C:\LabSite`, sets
  folder permissions and mounts the data disk as `S:`.
- **DC01** creates the domain and restarts twice. **MEMBER01** then joins it and restarts. Allow up to an hour.

If setup fails, read `C:\Lab\setup.log` on that server and restart it to try again.

## 7. Check the basic site

```sh
SITE=$(terraform output -raw site_url)
curl -s "$SITE/?health=1"     # should print ok
```

Open the address in a browser, vote, and post a test message. Then approve or reject it from WEB01:

```sh
$(terraform output -raw connect_to_web)
```

```powershell
C:\PHP\php.exe C:\LabSite\app\moderate.php list
C:\PHP\php.exe C:\LabSite\app\moderate.php reject 1
```

## 8. Put the alerts and admin pages on WEB01

The startup script installs only the poll and guestbook. Adding more files to it would replace WEB01 on every
change, so the alerts files are copied by hand. **Repeat this step whenever WEB01 is rebuilt.**

In the WEB01 session from step 7, download the files from this repository at a fixed commit, check every
fingerprint against `web01-live/SHA256SUMS`, and only then install them. Replace `COMMIT` with the full
commit ID of the version you want (for example the latest commit on `main`):

```powershell
$Commit = 'COMMIT'
$Base = "https://raw.githubusercontent.com/alanray31/windows-server-2022-lab/$Commit"
$Stage = 'C:\LabSite\staging'
$Files = @{
  'app/alerts.php'     = 'site/app/alerts.php'
  'app/outbox.php'     = 'site/app/outbox.php'
  'app/send-mail.ps1'  = 'site/app/send-mail.ps1'
  'public/alerts.php'  = 'site/public/alerts.php'
  'public/admin.php'   = 'site/public/admin.php'
  'public/alerts.css'  = 'site/public/alerts.css'
  'public/index.php'   = 'web01-live/public/index.php'   # adds the alerts link
  'public/style.css'   = 'web01-live/public/style.css'
}
New-Item -ItemType Directory "$Stage\app", "$Stage\public" -Force | Out-Null
$Sums = @{}
(Invoke-WebRequest "$Base/web01-live/SHA256SUMS" -UseBasicParsing).Content -split "`n" |
  Where-Object { $_ } | ForEach-Object { $h, $p = $_ -split '\s+', 2; $Sums[$p.Trim()] = $h }
foreach ($Name in $Files.Keys) {
  $Out = Join-Path $Stage $Name
  Invoke-WebRequest "$Base/$($Files[$Name])" -OutFile $Out -UseBasicParsing
  $Hash = (Get-FileHash $Out -Algorithm SHA256).Hash.ToLower()
  if ($Hash -ne $Sums[$Name]) { throw "Fingerprint mismatch for $Name. Nothing was installed." }
}
foreach ($Name in $Files.Keys) {
  Copy-Item (Join-Path $Stage $Name) (Join-Path 'C:\LabSite' $Name) -Force
}
Remove-Item $Stage -Recurse -Force
Get-ChildItem C:\LabSite -Recurse -Filter *.php | ForEach-Object { C:\PHP\php.exe -l $_.FullName }
```

If you changed one of these files on purpose, update `web01-live/SHA256SUMS` in the same pull request first,
or the check stops the copy.

Then create the email task. It runs every 2 minutes as SYSTEM, and never starts a second copy while one is running:

```powershell
$Action = New-ScheduledTaskAction -Execute 'powershell.exe' `
  -Argument '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\LabSite\app\send-mail.ps1'
$Trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2)
$Settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 10) `
  -MultipleInstances IgnoreNew -StartWhenAvailable
Register-ScheduledTask -TaskName 'LabSite-SendAlertMail' -Action $Action -Trigger $Trigger `
  -Settings $Settings -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
Get-ScheduledTask LabSite-SendAlertMail | Select-Object TaskName, State
```

The script uses the AWS Tools for PowerShell (`AWSPowerShell`) that come with AWS Windows images. Check with
`Get-Module -ListAvailable AWSPowerShell`.

Open `$SITE/alerts.php` and `$SITE/admin.php`; both should load.

## 9. Allow WEB01 to send email

Alert emails go out through Amazon SES in us-east-1 from `alerts@be-fierce.com`. Until all three items below
are done, the task safely sends nothing and sign-ups wait in the queue.

1. **Verify the domain.** In the SES console (us-east-1), create a domain identity for `be-fierce.com` with
   Easy DKIM, then add the 3 DKIM CNAME records where the domain's DNS is managed. Wait until it shows Verified.
2. **Leave the sandbox.** In SES, Account dashboard, request production access. While in the sandbox,
   SES can email only verified addresses, and the task waits.
3. **Give WEB01's role permission.** This is an IAM change, so review it first. Lab Terraform doesn't manage
   this policy. Rebuilding WEB01 keeps it, but `scripts/lab.sh destroy` deletes the role with it, so add it
   again after every full rebuild. Replace `ACCOUNT_ID`:

   ```sh
   aws iam put-role-policy --role-name ucertify-ws22-web-role --policy-name send-alert-mail \
     --policy-document '{
       "Version": "2012-10-17",
       "Statement": [
         {"Sid": "ReadQuota", "Effect": "Allow", "Action": "ses:GetAccount", "Resource": "*"},
         {"Sid": "SendAlerts", "Effect": "Allow", "Action": "ses:SendEmail",
          "Resource": "arn:aws:ses:us-east-1:ACCOUNT_ID:identity/be-fierce.com",
          "Condition": {"StringEquals": {"ses:FromAddress": "alerts@be-fierce.com"}}}
       ]}'
   ```

   Replace `ucertify-ws22` if you changed `name_prefix`.

Check from WEB01: `Get-SES2Account -Region us-east-1 | Select-Object ProductionAccessEnabled, SendingEnabled`
should show `True True`.

## 10. Custom address `alerts.be-fierce.com`

The certificate and DNS record are managed with the be-fierce.com domain (the be-fierce.com repository's
`infra/`), not in this lab.

1. Request a public ACM certificate for `alerts.be-fierce.com` **in us-east-1** (CloudFront requires that
   region), using DNS validation, and add its validation record. Wait until it is Issued.
2. In `terraform.tfvars`, set:

   ```hcl
   site_domain_name     = "alerts.be-fierce.com"
   site_certificate_arn = "arn:aws:acm:us-east-1:ACCOUNT_ID:certificate/..."
   ```

3. Run `scripts/lab.sh plan`. It should change only the CloudFront distribution, then run `scripts/lab.sh build`.
4. Point `alerts.be-fierce.com` at the distribution's domain (`d....cloudfront.net`): a Route 53 alias record,
   or a CNAME with another DNS provider.
5. Check: `curl -s https://alerts.be-fierce.com/?health=1` prints `ok`.

## 11. Invite the admins

On WEB01, once for each person:

```powershell
C:\PHP\php.exe C:\LabSite\app\outbox.php invite person@example.com "Full Name"
```

The task emails a setup link within about 2 minutes. It works once, for 72 hours. The person chooses a
password of at least 12 characters at `/admin.php`.

## 12. Final checks

| Check | How | Expected |
|---|---|---|
| Site health | `curl -s https://alerts.be-fierce.com/?health=1` | `ok` |
| Poll and guestbook | Vote and post on `/` | Vote counts; message waits for approval |
| Alerts link | Home page | "Get Be Fierce NFL Predictor email alerts" link is there |
| Sign-up | Sign up with your own address on `/alerts.php` | Confirmation email arrives; the link and its button confirm |
| Admin | Sign in on `/admin.php` | Counts include your sign-up |
| Email task | `Get-ScheduledTaskInfo LabSite-SendAlertMail` | Last result `0`, next run within 2 minutes |
| Files match | Fingerprint check in `web01-live/README.md` | Every line matches `SHA256SUMS` |
| Domain | `17-health-check.ps1` on DC01 and MEMBER01 (README, "Run the exercises") | All checks pass |
| Costs | AWS Billing, over the next day | Only the lab's resources |

## Rebuild only WEB01

A change to a startup file (see PHP-HOW-TO.md, section 9), the PHP version or `web-bootstrap.ps1.tftpl`
replaces WEB01 on the next `scripts/lab.sh build`. The address, votes, messages, sign-ups and admins are kept.
Afterward repeat step 8. Steps 9 to 11 stay done.

## Pause or remove

- **Schedule:** by default DC01 and MEMBER01 start at 7 AM on weekdays and stop at 10 PM nightly (Boise time).
  See *Save money and clean up* in the README to change it.
- **Pause:** set `power_state = "stopped"` and run `scripts/lab.sh build`. With the schedule on, this pauses
  only WEB01. Disks and the fixed IP still cost money.
- **Remove:** `scripts/lab.sh destroy` deletes the lab, including WEB01's role and its email permission. It
  keeps the database disk, the SES domain and the certificate. After the next build, repeat steps 8 and 9.3,
  then update the `alerts.be-fierce.com` record (step 10.4), because the new distribution has a new address.

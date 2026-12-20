# Windows Server 2022 Lab

A Terraform lab on AWS for studying Windows Server 2022. It creates an Active Directory domain with a
domain controller (DC01) and a member server (MEMBER01), plus a public PHP site on a separate IIS server
(WEB01). It also has practice scripts for topics in
uCertify's *Mastering Windows Server 2022*.

> **This costs money.** AWS charges for running Windows servers, disks, and public IP addresses. Check
> prices in the [AWS Pricing Calculator](https://calculator.aws/) first, and delete the lab when you finish.

This is an independent study project. It is not from or endorsed by uCertify, Microsoft, or AWS, and it
contains no uCertify lessons, labs, or answers. It does not show that any course work was completed.

## Status

| Check | Status |
|---|---|
| Terraform formatting, validation, and tests with a mock AWS provider | Run by [GitHub Actions](../../actions/workflows/checks.yml) |
| PowerShell syntax and code checks | Run by GitHub Actions |
| PHP site tests, using a real database and local web server | Run by GitHub Actions on Linux |
| Build and destroy command tests, using fake AWS and Terraform commands | Run by GitHub Actions |
| Secret and security scans | Run by GitHub Actions; accepted findings are explained in `.trivyignore` |
| Read-only Terraform plan in AWS | v1.0.0 passed on 2026-12-01. Not yet run with the PHP site |
| Live PHP endpoint | [Open the site](https://d2370yoijdsyc7.cloudfront.net); health check returned `ok` on 2026-12-08 |

## CIS 64 Final subsite (cis64.keytouch.me)

`cis64.tf` adds a signed-in PHP subsite on WEB01 at https://cis64.keytouch.me/cis64/ (code in
`alanray31/keytouch.me`, folder `cis64/`). It has its own CloudFront distribution and ACM certificate
and serves only `/cis64/`. Unlike the lab site, CloudFront reaches WEB01 over **HTTPS**
(`cis64-origin.keytouch.me`, port 443 from CloudFront only), because the subsite has sign-ins. The
certificate on IIS is from Let's Encrypt, obtained and renewed on WEB01 through a Route 53 DNS check.
WEB01's role may change only `_acme-challenge.cis64-origin.keytouch.me` (TXT) and send email only as
alerts@be-fierce.com. Nothing here changes WEB01's startup script, so it never replaces the server.
The site, MariaDB and certificate are installed afterwards with `cis64/server/deploy-web01.ps1`
through Run Command. Set `cis64_domain_name = null` to leave all of it out.

## Design

```mermaid
flowchart LR
  admin["Your computer"] -->|"Session Manager tunnel, no open ports"| ssm["AWS Systems Manager"]
  subgraph vpc["VPC 10.20.0.0/16"]
    dc["DC01 10.20.1.10<br/>AD DS and DNS"]
    member["MEMBER01 10.20.1.20<br/>Desktop or Server Core"]
    member <-->|"domain traffic"| dc
  end
  dc -->|"outbound HTTPS"| ssm
  member -->|"outbound HTTPS"| ssm
  params[("Encrypted passwords")] -.->|"only its own"| dc
  params -.->|"only its own"| member
  visitors["Visitors"] -->|HTTPS| cf["CloudFront"]
  cf -->|"HTTP, from CloudFront addresses only"| web["WEB01<br/>IIS, PHP and SQLite<br/>not in the domain"]
  web --- data[("Database disk<br/>separate Terraform state<br/>kept after destroy")]
```

- **Separate public site:** WEB01 is not in the domain, has its own firewall rules, and cannot read any lab
  passwords. Only CloudFront addresses can connect, and visitors must use HTTPS.
- **Separate database:** votes and messages are on their own encrypted disk, with their own Terraform
  state in `data/`. Building or destroying the lab never deletes the disk. Setup formats it only if it is
  completely blank. Terraform blocks deleting it, and `lab.sh` has no command to delete it.
- **US regions only:** the lab and database can use only `us-east-1`, `us-east-2`, `us-west-1`, or
  `us-west-2`, and both must use the same one. CloudFront is a global service, so visitors may connect
  through locations outside the US.
- **No open ports on the domain servers:** inbound internet traffic is blocked by default. Direct RDP can be allowed from only
  one address. The servers have public IP addresses for outbound access, which avoids the cost of a NAT
  gateway.
- **Protected passwords:** Terraform creates them and sends them to encrypted Parameter Store values. They
  are never saved in Git, plans, state, or startup scripts.
- **Limited access:** each server can read only the passwords it needs. MEMBER01 joins the domain with a
  standard account, not the domain administrator.
- **Protected servers:** disks are encrypted and IMDSv2 is required. A new Windows image does not replace a
  server.
- **Setup that can resume:** each setup step runs only if needed. If setup fails, it tries again the next
  time the server starts.

## Files

| Path | Purpose |
|---|---|
| `versions.tf`, `variables.tf`, `outputs.tf` | Versions, settings, and connection commands |
| `network.tf` | VPC, subnet, and firewall rules |
| `iam.tf`, `passwords.tf` | Server permissions and encrypted passwords |
| `main.tf` | Servers and whether they are running |
| `dc-bootstrap.ps1.tftpl`, `member-bootstrap.ps1.tftpl` | Automatic server setup |
| `web.tf`, `web-bootstrap.ps1.tftpl`, `site/` | Public site: AWS resources, setup, and PHP code |
| `data/` | Separate database disk, with its own state and tests |
| `scripts/lab.sh` | Plan, build, check, and destroy commands for the lab, plus plan and build commands for the database |
| `labs/` | Practice scripts |
| `tests/` | Terraform, PHP site, and script tests that need no AWS account |
| `docs/evidence-checklist.md` | Blank checklist for your own work |
| `docs/PHP-HOW-TO.md` | What the PHP site does, file by file, and how to run, test, change and deploy it |
| `docs/RECREATE.md` | Step-by-step rebuild of the whole lab and PHP site, including the alerts pages, email task and custom address |
| `web01-live/` | The two files that differ on the live WEB01, and fingerprints of all 12 live files |

## Review without AWS

You need [Terraform](https://developer.hashicorp.com/terraform/install) 1.11 or newer. These commands need
no AWS account, create nothing, and cost nothing:

```sh
git clone https://github.com/alanray31/windows-server-2022-lab.git
cd windows-server-2022-lab
terraform init -backend=false
terraform validate
terraform test
terraform -chdir=data init -backend=false
terraform -chdir=data test
python3 -m unittest discover -s tests   # Runs the site tests if PHP with SQLite is installed
```

## Build the lab

Use macOS, Linux, or WSL. You also need `curl`, the AWS CLI, the
[Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html),
an RDP app, and permission to create these resources. Sign in with temporary IAM Identity Center
credentials; do not create or store long-term access keys.

1. Optional: copy `terraform.tfvars.example` to `terraform.tfvars` and change the settings. Do not add
   passwords.
2. Set up remote Terraform state. Run this in the same AWS account that owns the lab. It creates a private,
   versioned S3 bucket and migrates local state if present; it does not create or change the lab servers:

   ```sh
   scripts/lab.sh state-init
   ```

   Review the account suffix before confirming. The script refuses to migrate a local state file whose AWS
   resource ARNs belong to another account. The bucket uses encryption, S3 public-access blocking, TLS-only
   access, and Terraform lock files. State can contain secrets: never commit state files or plans to Git.
   Keep local state backups until you verify the remote state.
3. Create the database disk once. Review its plan, then type `data-build`. **AWS charges for the disk until
   you delete it, even after the lab is destroyed.** Skip this step if you turn the site off:

   ```sh
   scripts/lab.sh data-plan
   scripts/lab.sh data-build
   ```

4. Review the lab's plan. This creates nothing:

   ```sh
   scripts/lab.sh plan
   ```

5. Build the lab. Review the plan again, then type `build`. **AWS charges start now:**

   ```sh
   scripts/lab.sh build
   ```

   It waits for the PHP site, then shows its address. To see the address again, run
   `terraform output -raw site_url`.

6. Allow up to an hour for the domain servers. DC01 restarts twice, then MEMBER01 joins the domain and restarts.

The lab and its separate database disk use different keys in the private S3 state bucket. The bucket is
account-specific: changing AWS accounts uses a different bucket and does not move existing resources or
state between accounts.

GitHub Actions checks pull requests but has no AWS credentials and does not deploy. Review and merge code
changes first, then run `scripts/lab.sh plan` and the explicitly confirmed build command from an
IAM-Identity-Center-authenticated local session.

## Connect

1. Run `terraform output rdp_tunnels`, copy a server's command, and leave it running. The tunnels use AWS
   Systems Manager; the server security groups do not allow inbound SSH or RDP from the internet.
2. Connect your RDP app to `localhost:13389` for DC01 or `localhost:13390` for MEMBER01.
3. Sign in as `CORP\Administrator`. Replace `CORP` if you changed `netbios_name`. On a Mac, this copies the
   password without showing it:

   ```sh
   aws ssm get-parameter --name /ucertify-ws22/domain-admin --with-decryption \
     --query Parameter.Value --output text | tr -d '\n' | pbcopy
   ```

   Replace `ucertify-ws22` if you changed `name_prefix`. Use the same AWS region as the lab, and clear the
   clipboard afterward. `member-admin` is the password for MEMBER01's local Administrator account.

Server Core has no desktop, so signing in opens a command window. If setup fails, read
`C:\Lab\setup.log`. To try again, restart the server.

## Public PHP site

Anyone with the link can vote in a poll or sign the guestbook. The site uses PHP and SQLite on IIS. **Messages
stay hidden until you approve them.** The guestbook has no admin page. To review messages:

1. Run `terraform output -raw connect_to_web`, then run the command it shows.
2. In that PowerShell window:

   ```powershell
   C:\PHP\php.exe C:\LabSite\app\moderate.php list
   C:\PHP\php.exe C:\LabSite\app\moderate.php approve 1
   C:\PHP\php.exe C:\LabSite\app\moderate.php reject 1
   ```

How the site is protected:

- **Entries:** database queries use parameters, and everything visitors enter is escaped. Forms need a
  signed token. The site limits entries by visitor and overall, with separate overall limits for votes and
  messages. Invalid entries do not count, and repeated messages are saved once. The database stops growing
  at 100,000 votes and 5,000 messages.
- **Privacy:** one secure cookie is used for voting and form security. The database stores a keyed code that
  changes each day, not the visitor's IP address. Visitors are told not to include private information.
- **Server:** PHP can change only its data and log folders, cannot make outbound connections, and does not accept file
  uploads. Setup checks PHP's official SHA-256 checksum and the Microsoft runtime's signature.
- **Limits:** people can clear cookies to vote again. CloudFront connects to WEB01 over HTTP, so never add
  logins, payments, or private data. Other CloudFront customers could also reach WEB01 if they knew its
  address, which could get around the visitor limit. The site-wide limits would still apply, but someone using many networks could use them up and block new
  entries for up to an hour. Stopping that would need a paid firewall such as AWS WAF.

### Be Fierce NFL Predictor alerts

WEB01 also runs the email alerts sign-up for be-fierce.com, at `https://alerts.be-fierce.com/alerts.php`
(set with `site_domain_name` and `site_certificate_arn`), and an invite-only admin page at `/admin.php`.

| File | Purpose |
|---|---|
| `site/public/alerts.php` | Sign-up, confirm, and unsubscribe pages |
| `site/public/admin.php` | Admin sign-in and sign-up counts |
| `site/public/alerts.css` | Extra styles for the two pages above |
| `site/app/alerts.php` | Database, limits, mail queue, and admin accounts |
| `site/app/outbox.php` | Command-line tool: queue pregame alerts, export mail, invite an admin |
| `site/app/send-mail.ps1` | Scheduled task `LabSite-SendAlertMail`, every 2 minutes as SYSTEM; sends through SES with WEB01's role |

**These files are not in WEB01's startup script.** [docs/RECREATE.md](docs/RECREATE.md), step 8, installs them
and creates the scheduled task after a rebuild. Adding them would make the next build replace WEB01, and
the startup script does not create the scheduled task. They were copied to `C:\LabSite` by hand, and this
repository is their source. After changing one, copy it to WEB01 with Session Manager and check it with
`C:\PHP\php.exe -l`. A rebuilt WEB01 does not have them until they are copied back. WEB01's `index.php` also has a hand-added
"Get Be Fierce NFL Predictor email alerts" link that the startup copy does not have.

To invite an admin, run `C:\PHP\php.exe C:\LabSite\app\outbox.php invite EMAIL "NAME"` on WEB01. The setup
link works once, for 72 hours.

> **Known risk:** CloudFront connects to WEB01 over HTTP, so admin passwords and sign-up email addresses
> cross the internet unencrypted between CloudFront and WEB01. Visitors still use HTTPS. To fix it, move
> WEB01 behind a CloudFront VPC origin (private subnet, no public address), or serve HTTPS from IIS.

Turn the site off with `create_public_site = false`. On an existing lab, that deletes WEB01 but keeps the
database. Changing the site, PHP version, or web setup makes the next build replace WEB01. The site goes
offline during the rebuild, but keeps its address, votes, and messages.

## Run the exercises

In PowerShell as Administrator on the server, download the files and allow scripts for this window only.
Read each script before running it. These are original practice exercises; they do not complete or submit
uCertify course work.

```powershell
New-Item -ItemType Directory C:\Lab -Force | Out-Null
Set-Location C:\Lab
Invoke-WebRequest https://github.com/alanray31/windows-server-2022-lab/archive/refs/heads/main.zip -OutFile lab.zip -UseBasicParsing
Expand-Archive lab.zip -DestinationPath . -Force
Set-Location .\windows-server-2022-lab-main\labs
Set-ExecutionPolicy -Scope Process RemoteSigned
.\17-health-check.ps1
.\04-active-directory.ps1 -WhatIf   # Preview first. Some steps depend on earlier ones.
```

Scripts that change settings support `-WhatIf` and can be run more than once. Start with the health check,
then preview and run only the practice areas you want:

| Practice area | Script | Where |
|---|---|---|
| Active Directory users, groups, and OUs | `04-active-directory.ps1` | DC01 |
| DNS records and an inactive DHCP scope | `05-dns-dhcp.ps1` | DC01 |
| Group Policy | `06-group-policy.ps1` | DC01 |
| Certificate Services | `07-certificates.ps1` | DC01; high-impact lab-only change |
| Network and domain connectivity | `08-network-diagnostics.ps1` | DC01 or MEMBER01 |
| SMB share permissions | `09-file-services.ps1` | DC01, after the AD exercise |
| Basic security settings | `10-hardening.ps1` | DC01 or MEMBER01 |
| Event log review | `11-event-log-review.ps1` | DC01 or MEMBER01 |
| Server inventory | `12-inventory.ps1` | DC01 or MEMBER01 |
| Health verification | `17-health-check.ps1` | DC01 and MEMBER01 |

For example, preview a change, inspect the output, then run it without `-WhatIf` only if you intend to
make that lab change:

```powershell
.\09-file-services.ps1 -WhatIf
.\09-file-services.ps1
```

The file-services exercise creates only the `C:\Lab\Shares\Sales` folder and `LabSales` share on DC01.
The event-log exercise saves a local report; inspect it for private details before sharing it.

## Chapter guide

Chapter names come from uCertify's
[public outline](https://www.ucertify.com/p/mastering-win-server.html). The exercises are original.

| Chapter | In this lab | Type |
|---|---|---|
| 1. Preface | Nothing to build | Reading |
| 2. Getting Started | Sign in and look around Server Manager on DC01 | Manual |
| 3. Installing and Managing | Terraform builds both servers; check them with `17-health-check.ps1` | Automated |
| 4. Active Directory | New forest, then `04-active-directory.ps1` | Automated |
| 5. DNS and DHCP | `05-dns-dhcp.ps1`. AWS handles DHCP in a VPC, so the practice scope is inactive | Automated |
| 6. Group Policy | `06-group-policy.ps1`, then move MEMBER01 to the Servers OU under Lab and test the policy | Automated and manual |
| 7. Certificates | `07-certificates.ps1` on DC01. For lab use only | Automated |
| 8. Networking | `Get-NetIPConfiguration`, `Test-NetConnection`, and `Resolve-DnsName`. The VPC uses IPv4 only | Manual |
| 9. Remote Access | Session Manager tunnels. VPN and DirectAccess are not included | Partial |
| 10. Hardening and Security | `10-hardening.ps1`, a short exercise rather than a full security baseline | Automated |
| 11. Server Core | Set `member_server_edition = "Core"` **before** the first apply | Automated |
| 12. PowerShell | `12-inventory.ps1`, then read and change the other scripts | Automated and manual |
| 13. Redundancy | Not included; it needs more servers and shared storage | Not included |
| 14. Containers | Not included | Not included |
| 15. Hyper-V | Not included; it needs servers that support nested virtualization | Not included |
| 16. Remote Desktop Services | Only administrator RDP. The full role needs licenses and more servers | Partial |
| 17. Troubleshooting | `17-health-check.ps1`, setup logs, and Event Viewer | Automated and manual |

## Save money and clean up

- **Check:** run `scripts/lab.sh status`. The `schedule` output shows when the servers start and stop.
- **Study-hours schedule (on by default):** DC01 and MEMBER01 start at 7 AM on weekdays and stop at 10 PM
  every night, Boise time. Change `schedule_start`, `schedule_stop` or `schedule_timezone` in
  `terraform.tfvars`, then run `scripts/lab.sh build`. Start them outside those hours from the EC2 console;
  the nightly stop still turns them off. WEB01 keeps running so the public site stays up. Set
  `schedule_web_server = true` to schedule it too (the site is offline while it is stopped), or
  `schedule_enabled = false` to turn the schedule off.
- **Lower-cost sizes:** DC01 and MEMBER01 use `t3a.medium`, WEB01 uses `t3a.small`, and each Windows disk is
  40 GB (`root_volume_size_gb`). A smaller disk takes effect only when a server is rebuilt, because AWS cannot
  shrink a disk. If WEB01 is slow, set `web_server_instance_type = "t3a.medium"`.
- **Pause:** after setup finishes, set `power_state = "stopped"`, then run `scripts/lab.sh build` and stop it
  with Ctrl+C when it starts waiting for the site. The site goes offline. Disks and WEB01's fixed IP address
  still cost money. Start DC01 before MEMBER01. With the schedule on, `power_state` applies only to the
  servers the schedule does not control.
- **Delete the lab:** this permanently erases the domain, and the site's address stops working. It keeps the
  database, so the next build has the same votes and messages at a new address. Save your evidence first. Run this in the same folder you built the lab from, read the list, and type
  `destroy` only if everything on it belongs to this lab:

  ```sh
  scripts/lab.sh destroy
  ```

  It deletes only what is in this folder's Terraform state. It then checks the lab's AWS region for leftover
  servers, networks, and fixed IP addresses with this lab's names. If it is interrupted, run it again. CloudFront can take several minutes to delete.

- Afterward, look in the AWS console for anything left behind, and check Billing over the next day or two.

## Limits

- This is for learning, not production. It has one domain controller, no backups, and no monitoring. The
  database disk is kept after a destroy, but it is not a backup. It has only one copy, in one zone.
- `domain_name` cannot end in `.example`. Windows DNS rejected those names in testing on a real server.
- This version cannot manage a lab outside its four US regions. Use the version that built the lab.
- MEMBER01 uses only DC01 for DNS. If DC01 is off, MEMBER01 may lose its Session Manager connection.
- Changing `name_prefix`, the domain, or network settings after the first apply can break or replace the
  lab. `member_server_edition` has no effect on an existing MEMBER01. Set these before the first apply.
- Anyone with enough access to the AWS account can read the passwords.
- Earlier commits contain example passwords. They are placeholders, and this version does not use them.

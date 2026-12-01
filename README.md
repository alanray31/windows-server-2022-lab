# Windows Server 2022 Lab

A Terraform lab on AWS for studying Windows Server 2022. It creates an Active Directory domain with a
domain controller (DC01) and a member server (MEMBER01). It also has practice scripts for topics in
uCertify's *Mastering Windows Server 2022*.

> **This costs money.** AWS charges for running Windows servers, disks, and public IP addresses. Check
> prices in the [AWS Pricing Calculator](https://calculator.aws/) first, and delete the lab when you finish.

This is an independent study project. It is not from or endorsed by uCertify, Microsoft, or AWS, and it
contains no uCertify lessons, labs, or answers. It does not show that any course work was completed.
[Claude Code](https://claude.com/claude-code) helped write it, and the commit history shows where.

## Status

| Check | Status |
|---|---|
| Terraform formatting, validation, and tests with a mock AWS provider | Run by [GitHub Actions](../../actions/workflows/checks.yml) |
| PowerShell syntax and code checks | Run by GitHub Actions |
| Secret and security scans | Run by GitHub Actions; accepted findings are explained in `.trivyignore` |
| Read-only Terraform plan in AWS | Passed on 2026-12-01: 21 resources to add. Nothing was created |
| **This version deployed on real servers** | **Not yet** |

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
```

- **No open ports:** inbound internet traffic is blocked by default. Direct RDP can be allowed from only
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
| `labs/` | Practice scripts |
| `tests/` | Terraform tests that need no AWS account |
| `docs/evidence-checklist.md` | Blank checklist for your own work |

## Review without AWS

You need [Terraform](https://developer.hashicorp.com/terraform/install) 1.11 or newer. These commands need
no AWS account, create nothing, and cost nothing:

```sh
git clone https://github.com/alanray31/windows-server-2022-lab.git
cd windows-server-2022-lab
terraform init -backend=false
terraform validate
terraform test
```

## Build the lab

You also need the AWS CLI, the
[Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html),
an RDP app, and permission to create these resources. Use temporary sign-in credentials, not long-term
access keys.

1. Optional: copy `terraform.tfvars.example` to `terraform.tfvars` and change the settings. Do not add
   passwords.
2. Review the plan, then apply that exact plan:

   ```sh
   terraform init
   terraform plan -out=lab.tfplan
   terraform apply lab.tfplan
   ```

3. Allow up to an hour for setup. DC01 restarts twice, then MEMBER01 joins the domain and restarts.

Terraform state stays on your computer, and Git ignores it. Keep it until you delete the lab, because
Terraform needs it for cleanup.

## Connect

1. Run `terraform output rdp_tunnels`, copy a server's command, and leave it running.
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

## Run the exercises

In PowerShell as Administrator on the server, download the files and allow scripts for this window only.
Read each script before running it:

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

Scripts that change settings support `-WhatIf` and can be run more than once.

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

- **Pause:** after setup finishes, set `power_state = "stopped"`, then plan and apply again. Disks still cost
  money. Start DC01 before MEMBER01.
- **Delete everything:** this permanently erases the lab. Save your evidence first. Run the command in this
  folder, read the list, and type `yes` only if everything on it belongs to this lab:

  ```sh
  terraform destroy
  ```

- Afterward, look in the AWS console for anything left behind, and check Billing over the next day or two.

## Limits

- This is for learning, not production. It has one domain controller, no backups, and no monitoring.
- MEMBER01 uses only DC01 for DNS. If DC01 is off, MEMBER01 may lose its Session Manager connection.
- Changing `name_prefix`, the domain, or network settings after the first apply can break or replace the
  lab. `member_server_edition` has no effect on an existing MEMBER01. Set these before the first apply.
- Anyone with enough access to the AWS account can read the passwords.
- Earlier commits contain example passwords. They are placeholders, and this version does not use them.

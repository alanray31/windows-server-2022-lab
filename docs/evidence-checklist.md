# Evidence checklist

This is a blank template. Check an item only after you have done it yourself and saved proof.

**Do not upload** passwords, AWS account IDs, public IP addresses, access keys, Terraform state, or uCertify
pages. Git ignores the `evidence/` folder. Check every screenshot before sharing it.

| Done | Chapter | What to show | Date | Proof |
|---|---|---|---|---|
| [ ] | Setup | `terraform test` passes | | |
| [ ] | Setup | Reviewed `terraform plan` before applying it | | |
| [ ] | 3 | Both servers pass `17-health-check.ps1` | | |
| [ ] | 4 | The Lab OU, its groups, and its disabled users | | |
| [ ] | 5 | CNAME and PTR lookups, and the inactive DHCP scope | | |
| [ ] | 6 | `gpresult /r /scope computer` on MEMBER01 shows the policy | | |
| [ ] | 7 | The certificate authority is running, and its root certificate is installed | | |
| [ ] | 8 | IPv4 settings and network test results | | |
| [ ] | 10 | Results from `10-hardening.ps1` | | |
| [ ] | 11 | `12-inventory.ps1` shows `Server Core` | | |
| [ ] | 12 | The inventory report, with a short explanation of the script | | |
| [ ] | 17 | A problem you caused, found, and fixed | | |
| [ ] | Cleanup | Your lab no longer appears in AWS, and charges have stopped | | |

## Reflection

1. Why can each server read only some of the passwords?
2. Why are remote desktop tunnels safer than opening port 3389?
3. Why is a certificate authority on a domain controller acceptable only in a lab?
4. What would you change before using this design in production?

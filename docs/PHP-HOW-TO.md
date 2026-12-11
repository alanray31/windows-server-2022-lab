# How-to: the PHP site on WEB01

This guide explains what the PHP code in `site/` does, how the pieces fit together, and how to run, test,
change and deploy it. To rebuild everything from nothing, follow [RECREATE.md](RECREATE.md).

## Contents

1. What PHP does here
2. How a request flows
3. File by file
4. The database
5. Security built into the code
6. Run it on your own computer
7. Everyday tasks
8. Test it
9. Deploy a change
10. Troubleshooting

---

## 1. What PHP does here

PHP is a programming language that runs **on the web server**. When someone opens a page, IIS runs the PHP
file. The file reads or saves data, then builds the HTML page the browser receives. Visitors see only the
output, never the PHP code.

On WEB01 (Windows Server 2022, IIS, PHP 8.5, SQLite), PHP runs:

| Page | Address | What it does |
|---|---|---|
| Home | `/` | A poll ("Which topic is most useful?") and a guestbook whose messages wait for approval. `/?health=1` answers `ok` for monitoring |
| Alerts sign-up | `/alerts.php` | Sign-up for **Be Fierce NFL Predictor email alerts**, with email confirmation and one-click unsubscribe |
| Admin | `/admin.php` | Invite-only sign-in that shows sign-up counts and emails waiting to send |
| Command-line tools | not on the web | Review guestbook messages, invite admins, queue and send alert emails |

The public address is `https://alerts.be-fierce.com` (or the CloudFront address from
`terraform output -raw site_url`).

## 2. How a request flows

```
Browser ──HTTPS──> CloudFront (alerts.be-fierce.com) ──HTTP──> IIS on WEB01
                                                               └─ PHP (C:\PHP\php-cgi.exe through FastCGI)
                                                                   ├─ C:\LabSite\public\*.php   pages people can open
                                                                   └─ C:\LabSite\app\*.php      shared code, not reachable from the web
                                                                       └─ SQLite database S:\data\site.db (separate disk)
```

Only CloudFront's addresses can reach WEB01. CloudFront adds the `CloudFront-Viewer-Address` header, which the
site uses for its per-visitor limits.

Every 2 minutes the scheduled task `LabSite-SendAlertMail` runs `app\send-mail.ps1` as SYSTEM. It:

1. downloads the public predictor feed `https://be-fierce.com/nfl/data.json`,
2. asks `app\outbox.php` to queue an alert for each game that kicks off in about an hour,
3. sends waiting emails through Amazon SES (us-east-1) from `alerts@be-fierce.com`, using WEB01's own AWS
   role, with no stored passwords or keys,
4. marks each email sent or failed, and writes problems to `C:\LabSite\logs\send-mail.log`.

It sends nothing while the SES account is still in sandbox mode, and it stays inside the account's daily quota
and sending rate.

## 3. File by file

### `site/public/` – pages people can open

| File | What it does |
|---|---|
| `index.php` | Home page: the poll and guestbook. Saves a vote or a message (messages wait for review) |
| `alerts.php` | Takes an email address and a consent tick, sends a confirmation link, and handles the confirm and unsubscribe links. Each link shows a button first, so email scanners that open links can't act on them |
| `admin.php` | First-time setup from an emailed link (choose a password), sign-in and sign-out, and a summary: confirmed, waiting and unsubscribed counts, emails waiting, and the latest sign-ups with addresses partly hidden |
| `style.css`, `alerts.css` | Page styles. `alerts.css` is only for the alerts and admin pages |
| `web.config` | IIS settings: `index.php` is the default page, no folder listings, only GET, HEAD and POST, request size limits |

### `site/app/` – shared code, outside the web root

| File | What it does |
|---|---|
| `lib.php` | Opens the database and creates its tables, signs form tokens (HMAC with a random key the server creates once), cleans text, and enforces rate limits per visitor and site-wide |
| `alerts.php` | Sign-up, confirm and unsubscribe; the email queue; pregame timing (about 1 hour before kickoff, never more than 30 minutes late); admin invitations, password rules, sign-in with lockout, and sessions |
| `outbox.php` | Command-line tool (refuses web requests): `pregame <file>`, `export [limit]`, `done <id>`, `fail <id> <reason>`, `invite <email> "<name>"` |
| `moderate.php` | Command-line tool: `list`, `approve <id>`, `reject <id>` |
| `send-mail.ps1` | The scheduled task's script (section 2) |

### `site/setup/`

| File | What it does |
|---|---|
| `data-disk.ps1` | Brings the separate data disk online as `S:`. It formats the disk only if it is completely blank, so data survives a rebuilt server |

### Setup outside `site/`

| File | What it does |
|---|---|
| `web.tf` | WEB01, its firewall, its fixed IP address, and the CloudFront distribution. Bundles 6 of the site files into the startup script |
| `web-bootstrap.ps1.tftpl` | WEB01's startup script: installs IIS and CGI, downloads PHP and checks its SHA-256, installs the Visual C++ runtime after checking its signature, writes `php.ini` (`open_basedir`, no uploads, no outbound URLs), creates the `LabSite` app pool and folder permissions, and mounts the data disk |
| `data/main.tf` | The encrypted data disk, with its own Terraform state, kept when the lab is destroyed |
| `web01-live/` | The two files that differ on the live server, and fingerprints of all 12 live files |

## 4. The database

One SQLite file: `S:\data\site.db` on WEB01, or `site.db` in the folder that `LAB_DATA_DIR` points to on your
computer. The code creates the tables the first time it runs.

| Table | Holds |
|---|---|
| `messages` | Guestbook messages and their status: pending, approved or rejected |
| `votes` | One vote per visitor (a random ID in a cookie, not a name or IP address) |
| `limits` | Rate-limit counters with expiry times |
| `settings` | The server's random signing key |
| `subscribers` | Alert sign-ups: email, status, dates, and signed confirm and unsubscribe tokens |
| `pregame_alerts` | Games already alerted, so no game is sent twice |
| `outbox` | Emails waiting to be sent, with tries and errors |
| `admins`, `admin_sessions`, `admin_log` | Admin accounts (password hashes only), sessions and a sign-in log |

The database is **never** stored in Git, because it holds subscriber emails and password hashes.

## 5. Security built into the code

- **Forms can't be submitted from other sites:** every form carries a signed token tied to the visitor's cookie.
- **Spam traps:** a hidden field people never fill in, plus per-visitor and site-wide rate limits.
- **Escaped output:** everything shown on a page goes through `h()` (`htmlspecialchars`).
- **No SQL injection:** every query uses parameters (`query($sql, $values)`).
- **Passwords:** at least 12 characters, stored with PHP's password hashing; 5 wrong tries lock the account for
  15 minutes; sessions end after 30 idle minutes.
- **Cookies:** `__Host-` prefix, Secure, HttpOnly, SameSite=Strict.
- **Headers:** a strict Content-Security-Policy, `X-Frame-Options: DENY`, `nosniff` and `no-store`.
- **Command-line tools refuse web requests:** they return 404 unless `PHP_SAPI` is `cli`.
- **Locked-down PHP:** it can change only `S:\data` and `C:\LabSite\logs`, cannot open outbound URLs, and
  accepts no uploads.
- **No secrets in the code:** the signing key is made on the server; email uses WEB01's AWS role.

**Known risk:** CloudFront connects to WEB01 over plain HTTP, so admin passwords and sign-up addresses cross the
internet unencrypted between CloudFront and WEB01. Visitors still use HTTPS. The fix is a CloudFront VPC origin
or HTTPS on IIS.

## 6. Run it on your own computer

You need PHP 8.1 or newer with `pdo_sqlite` (`php -m` lists your extensions).

- **Mac:** `brew install php`
- **Linux:** `sudo apt install php-cli php-sqlite3`
- **Windows:** download PHP from windows.php.net, add it to PATH, and enable `extension=pdo_sqlite` in `php.ini`

```bash
git clone https://github.com/alanray31/windows-server-2022-lab.git
cd windows-server-2022-lab
mkdir -p local-data
LAB_DATA_DIR=$PWD/local-data php -S 127.0.0.1:8080 -t site/public
```

Windows PowerShell:

```powershell
New-Item -ItemType Directory local-data -Force | Out-Null
$env:LAB_DATA_DIR = "$PWD\local-data"; php -S 127.0.0.1:8080 -t site\public
```

Open http://127.0.0.1:8080, `/alerts.php` and `/admin.php`. Browsers accept `__Host-` cookies only over HTTPS,
so a form sent over plain http may say the page expired. The automated tests (section 8) cover form posts.
Delete `local-data` when you finish; don't commit it.

## 7. Everyday tasks

On WEB01, open a session with the command from `terraform output -raw connect_to_web`, then use
`C:\PHP\php.exe C:\LabSite\app\...`. On your computer, use `php site/app/...` with `LAB_DATA_DIR` set.

| Task | Command |
|---|---|
| See guestbook messages waiting for review | `moderate.php list` |
| Approve or reject one | `moderate.php approve 12` / `moderate.php reject 12` |
| Invite an admin (setup link works once, for 72 hours) | `outbox.php invite person@example.com "Full Name"` |
| See emails waiting to send | `outbox.php export` |
| Queue pregame alerts from a saved feed | `outbox.php pregame upcoming.json` |
| Pause or resume alert emails | `Disable-ScheduledTask LabSite-SendAlertMail` / `Enable-ScheduledTask LabSite-SendAlertMail` |
| Check the site is up | Open `https://alerts.be-fierce.com/?health=1`; it should say `ok` |
| Read errors | `C:\LabSite\logs\php-errors.log` and `C:\LabSite\logs\send-mail.log` |

## 8. Test it

These need no AWS account:

```bash
find site -name '*.php' -exec php -l {} +      # syntax check every PHP file
python3 -m unittest discover -s tests -v       # site, alerts, admin and lab script tests
```

The Python tests start PHP's built-in server with a temporary database and post real forms, including the
CloudFront header. GitHub Actions runs them, plus Terraform, PowerShell and security checks, on every pull request.

## 9. Deploy a change

GitHub Actions only checks code. Nothing deploys automatically.

1. Change the file in `site/`, run the tests, open a pull request and merge it after the checks pass.
2. Then it depends on the file:

| Changed file | How it reaches WEB01 |
|---|---|
| `index.php`, `style.css`, `web.config`, `lib.php`, `moderate.php`, `data-disk.ps1` (the startup bundle) | `scripts/lab.sh plan`, review it, then `scripts/lab.sh build`. **This replaces WEB01**: the site is offline for up to 30 minutes, keeps its address and data, and then needs step 8 of [RECREATE.md](RECREATE.md) again |
| `alerts.php` (either one), `admin.php`, `alerts.css`, `outbox.php`, `send-mail.ps1` | Copy the file to `C:\LabSite` over a Session Manager session and check it with `C:\PHP\php.exe -l`. No rebuild |

3. Update `web01-live/` so it still matches the server.

## 10. Troubleshooting

| Problem | Likely cause and fix |
|---|---|
| "The site is temporarily unavailable." | PHP couldn't open the database. On WEB01, check that `S:` is online and `S:\data` exists (re-run `C:\LabSite\setup\data-disk.ps1`); locally, check `LAB_DATA_DIR` |
| "The page expired. Please try again." | The form token didn't match the cookie: cookies are off, the page was open too long, or you're on plain http |
| CloudFront shows 502 or 504 | WEB01 is stopped or still starting. Run `scripts/lab.sh status`; setup can take up to 30 minutes after a build |
| Alert emails aren't arriving | Check that `LabSite-SendAlertMail` is Ready, read `send-mail.log`, and run `outbox.php export`. SES must be out of sandbox, `be-fierce.com` must be verified in SES, and WEB01's role needs SES permission (RECREATE.md step 9) |
| Admin account locked | Wait 15 minutes, or send a new invite |
| `could not find driver` | `pdo_sqlite` is missing: enable `extension=pdo_sqlite` in `php.ini` |
| Alerts pages are missing after a rebuild | Expected: copy them back with RECREATE.md step 8 |

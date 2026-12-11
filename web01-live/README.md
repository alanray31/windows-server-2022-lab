# What is running on WEB01 today

This folder records the PHP site as it runs on WEB01 (`C:\LabSite`), so it can be rebuilt exactly.

- `SHA256SUMS` lists the SHA-256 fingerprint of all 12 files in `C:\LabSite` (`app/`, `public/`, `setup/`).
- 10 of those files are identical to `site/` in this repository.
- 2 files differ. Their live versions are here:

| File | How the live copy differs from `site/` |
|---|---|
| `public/index.php` | Has a hand-added link under the guestbook: "Get Be Fierce NFL Predictor email alerts", pointing to `/alerts.php` |
| `public/style.css` | Also holds the styles for the alerts and admin pages. In `site/` those styles moved to `public/alerts.css`, so the startup bundle stays unchanged |

**Why the difference exists:** WEB01's startup script copies only `index.php`, `style.css`, `web.config`,
`lib.php`, `moderate.php` and `data-disk.ps1` (see `local.site_files` in `web.tf`). Changing any of those
files makes the next `scripts/lab.sh build` replace WEB01. So the alerts files and the link were copied to
the server by hand. `docs/RECREATE.md`, step 8, puts them back after a rebuild.

## Check that the server still matches

On WEB01, in PowerShell:

```powershell
Get-ChildItem C:\LabSite\app, C:\LabSite\public, C:\LabSite\setup -File |
  ForEach-Object { '{0}  {1}' -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower(),
    $_.FullName.Substring(11).Replace('\', '/') } | Sort-Object { $_.Substring(66) }
```

Compare the output with `SHA256SUMS`. If a file changed on purpose, copy it here and update its line with
`sha256sum`.

Do not add the database (`S:\data\site.db`), logs or backups here. They hold email addresses and password hashes.

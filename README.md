# Nemvo Share

Share notes and files from WordPress through secret links, with optional passwords, expiry and burn after reading. Files are encrypted on your own server and can only be downloaded through the link.

![What the recipient sees](.wordpress-org/screenshot-3.png)

## What it does

- **Notes, files or both.** Write a note, drag in files, or both. Uploads show a progress bar with speed and time left, and go up in chunks, so PHP's upload limit doesn't cap the file size. The limits and free disk space are shown where you upload.
- **Secret links.** Every share gets a link like `https://example.com/share/k3XwP9…/` (24 random characters, 143 bits). Copy it, email it, preview it, switch it off, or give the share a new link.
- **Link only, or link and password.** Chosen per share. Strong passwords are generated for you (`Kp7w-M3qa-xT9e-Vh4c`) or you type your own. Recipients use a normal form on your site, not HTTP basic auth. Five wrong passwords pause attempts for 15 minutes.
- **Time limits.** 1 hour, 1 day, 7 days, 30 days, a date you pick, or no limit.
- **Burn after reading.** The share can be opened once. The recipient first sees an Open button, so link previews in Slack, Teams or Outlook don't use it up. After opening, that browser has a set time (60 minutes by default) to read and download, and the share is destroyed as soon as every file has been downloaded completely. A note on its own is destroyed the moment it's shown.
- **Automatic deletion.** Optionally delete files and note from the server when a share expires or is burned. Expiry and burning are enforced on every request; an hourly clean-up handles links nobody visits.
- **Looks like your site.** The share opens inside a normal WordPress page, with your theme's header, footer, fonts and buttons, in block and classic themes. The recipient sees the title (for a share with a password only after entering it; before that the page says "Protected share"), the share's settings (expiry, burn after reading, password, deletion), the note with a copy button, and a download button next to each file name.
- **Activity.** Views, downloads, wrong passwords, expiry and burning per share, without recording who opened it. Password attempts carry a keyed hash of the visitor's IP address for the rate limit, removed after 15 minutes (see [Privacy](#privacy)). Optional email the first time a share is opened.

![Creating a share](.wordpress-org/screenshot-1.png)

## Security

| | |
|---|---|
| Files on disk | Encrypted with XChaCha20-Poly1305 in 256 KiB blocks, a random key per file. Block number and file size are authenticated, so blocks can't be swapped, reordered or cut off. Independent blocks make resumable (Range) downloads possible. |
| Storage folder | `wp-content/uploads/nemvo-share-<random>/` with Apache and IIS deny rules, random file names without extensions. Always inside the uploads folder (`wp_upload_dir()`). Settings and Site Health test it with a real request and show the nginx rule if needed. |
| File types | The types WordPress allows the user in the Media Library (`get_allowed_mime_types()`, so `upload_mimes` applies), minus HTML, JavaScript, SVG and PHP whatever the user's rights. Checked for editor uploads, uploads without JavaScript and WP-CLI; refused files get 415. |
| Database | Notes, links, passwords and file keys are encrypted. Links are found by their SHA-256 hash. Passwords are also hashed with `wp_hash_password()`. |
| Encryption key | Random key in the options table, or `NEMVO_SHARE_KEY` in wp-config.php so shares created with it can't be decrypted from a database copy alone. Both keys are tried when decrypting, so adding the constant later keeps older shares readable (with the database key's weaker protection). |
| Title | With a password, the share's title is part of what the password protects: until it is entered, the page heading, `<title>`, the download form (403) and everything else in the response show "Protected share". The "Email link" button leaves it out of the subject too. |
| Access | After the password, an HttpOnly, SameSite=Lax cookie scoped to the share's path, signed with the site's salts and bound to the current password hash, link and burn claim. Changing the password or link logs everyone out of the share. |
| Burn after reading | One browser claims the share in an atomic `UPDATE … WHERE opened_at IS NULL`; any other browser gets 410 Gone from then on. |
| Responses | Share pages: `Cache-Control: no-store`, `X-Robots-Tag: noindex`, `Referrer-Policy: no-referrer`, `DONOTCACHEPAGE`, kept out of sitemaps and page lists. Downloads: always `attachment`, `application/octet-stream`, `nosniff`, `Content-Security-Policy: sandbox`. |
| Deleting | Removing a file deletes it and its key, so copies in old backups can't be decrypted with a newer database. |

## Requirements

WordPress 6.3 or later, PHP 7.4 or later. The PHP sodium extension is used when available (it is in nearly every PHP build); otherwise WordPress's bundled sodium_compat does the encryption, more slowly.

## Install

Download `nemvo-share-x.y.z.zip` from [Releases](https://github.com/nemvoit/nemvo-share/releases) and upload it under **Plugins › Add New › Upload Plugin**. Activating it creates a **Share** page; links open under `/share/…`. Then go to **Nemvo Share › Add New Share**.

Recommended: open **Nemvo Share › Settings** and copy the `define( 'NEMVO_SHARE_KEY', '…' );` line into wp-config.php.

## Configuration

Everything is on the settings page: the share page, defaults for new shares, the largest file, the burn-after-reading window, how long a password is remembered, how long ended shares are kept, the button colour, and whether uninstalling deletes everything.

| wp-config.php constant | Purpose |
|---|---|
| `NEMVO_SHARE_KEY` | Encryption key kept out of the database. Any long random string; the settings page generates one. |
| `NEMVO_SHARE_STORAGE` | No longer used since 1.0.3 (files always stay in the uploads folder). While it is defined, Settings and Site Health say how to move the files it pointed at. |

| Filter / action | Purpose |
|---|---|
| `nemvo_share_capability` | Capability needed to manage shares (default `manage_options`). |
| `nemvo_share_password_attempts` | Wrong passwords before the 15-minute pause (default 5). |
| `nemvo_share_client_ip` | Visitor IP for the rate limit, for sites behind a reverse proxy. |
| `nemvo_share_allow_file` | Return `false` or a `WP_Error` to refuse a file (receives name, size, MIME type). Only called for allowed file types; it can't allow a refused one. |
| `nemvo_share_downloaded` (action) | A file was downloaded completely. Receives the share and file rows. |
| `nemvo_share_ended` (action) | A share expired or was burned. Receives the share and `expired` or `burned`. |

### nginx

**On nginx, add this rule** to the site's `server { … }` block, before any `location ~ \.php$` block, and reload nginx:

```nginx
location ~* /uploads/nemvo-share-[a-z0-9]+/ { deny all; }
```

Why: shared files live in the uploads folder, in `nemvo-share-<random>/` (usually `wp-content/uploads/nemvo-share-<random>/`). The plugin puts `.htaccess` (Apache) and `web.config` (IIS) files there that refuse direct requests, but nginx ignores them. Without the rule, anyone who knew or guessed a stored file's URL could fetch it from the web server directly, bypassing the share page's password, expiry and burn-after-reading checks.

The files stay encrypted regardless: each one has a random name without an extension and its own key, kept encrypted in the database and used only by the share page. A file fetched directly is unreadable, so the rule is the second line of defence, not the only one. **Nemvo Share › Settings** and **Tools › Site Health** test the folder with a real request and show the rule when it is missing.

## Privacy

- **Access cookie** `nemvo_share_<id>`: set after the right password or after opening a burn-after-reading share; HttpOnly, SameSite=Lax, limited to the share's path, holds an expiry, a signature and (for burn after reading) a random claim. At most `unlock_hours` (12 by default), never past the share's end.
- **Password attempts** are logged with an HMAC of the visitor's IP address (keyed with the site's salts) for the rate limit. The address itself is never stored; the hash is removed after 15 minutes, by the next hourly clean-up at the latest.
- **Activity** records when a share was viewed or downloaded, not who.
- **Share page**: activation creates a published page "Share" (slug `share`).
- **No external services.** The only outgoing request is the storage check to the site's own URL (at most once a day, or on "Check again").

## Styling

The share takes the theme's fonts, text colour and spacing. Borders and tints are mixed from the text colour, so dark themes work too. Buttons use the theme's primary colour (or its contrast colour), with black or white text, whichever reads better. Override with one plain rule; the defaults have zero specificity, so no `!important` is needed:

```css
.nvs-share {
	--nvs-accent: #0a7d48;   /* button colour */
	--nvs-radius: 4px;       /* boxes */
	--nvs-note-font: inherit; /* note in the body font instead of monospace */
}
```

| Token | Default |
|---|---|
| `--nvs-accent` | `--wp--preset--color--primary`, then `--accent`, then `--wp--preset--color--contrast`, then `#1f2937` |
| `--nvs-on-accent` | Black or white, from the accent's lightness |
| `--nvs-radius` | `10px` |
| `--nvs-border`, `--nvs-soft`, `--nvs-muted` | 18 %, 4.5 % and 70 % of the text colour |
| `--nvs-warn`, `--nvs-danger` | `#b45309`, `#c02626` |
| `--nvs-note-font` | System monospace |

To change the markup, copy `nemvo-share/templates/share.php` to `your-theme/nemvo-share/share.php`.

## How burn after reading works

```
recipient opens link ──► title*, settings and [Open share]     (GET: nothing is used up)
        │ POST (with the password, if there is one)
        ▼
UPDATE … SET opened_at, claim_hash, burn_deadline WHERE opened_at IS NULL   ── one browser wins
        │ claim cookie (HttpOnly, path-scoped)
        ▼
note + downloads for that browser only ──► every file downloaded completely, or deadline ──► burned
                                                                                   └─ contents deleted (if set)
any other browser, any time after the claim ──► 410 "already opened"
```

\* With a password, a neutral heading and the password form instead; the right password opens the share in one step.

A note-only share is shown in the response to the Open button and burned in the same request.

## WP-CLI

```sh
wp nemvo-share create --title="Contract" --file=contract.pdf --password=auto --expires=7d
echo "s3cret" | wp nemvo-share create --title="Wi-Fi" --note=- --burn --porcelain
wp nemvo-share list --status=active --fields=id,title,url,password
wp nemvo-share delete 12 13
wp nemvo-share cleanup        # end expired shares and delete contents now
```

## Development

The dev container (`.devcontainer/`) runs WordPress (official `wordpress:php8.3-apache` image), MariaDB and Mailpit. `setup.sh` installs WordPress, activates the plugin from the mounted folder and creates demo shares. PHP keeps its default 2 MB upload limit on purpose, so chunked uploads are always exercised.

```sh
docker compose -f .devcontainer/docker-compose.yml up -d
docker compose -f .devcontainer/docker-compose.yml exec wordpress bash /workspace/.devcontainer/setup.sh
```

| | |
|---|---|
| WordPress | http://localhost:8070 (admin / admin) |
| Mailpit | http://localhost:8075 |

### Tests

```sh
cd tests/e2e && npm install && npm test   # real Chrome: create a share with chunked uploads, unlock, download, burn
node tests/e2e/assets.mjs                 # regenerate .wordpress-org/ screenshots and icons
./build.sh                                # dist/nemvo-share-<version>.zip
./smoke-test.sh dist/nemvo-share-1.0.3.zip # clean WordPress, flows over HTTP, Plugin Check, PHP 7.4 lint, uninstall
SMOKE_DB=mysql ./smoke-test.sh dist/nemvo-share-1.0.3.zip   # the same on MySQL 8.4 instead of MariaDB 11.4
tests/upgrade-test.sh dist/nemvo-share-1.0.2.zip dist/nemvo-share-1.0.3.zip mysql   # update from an older zip (mariadb or mysql)
phpcs --standard=phpcs.xml.dist            # WordPress Coding Standards 3 + PHPCompatibilityWP, as in CI
```

See [PUBLISHING.md](PUBLISHING.md) for releases and WordPress.org.

## Changelog

### 1.0.4

- Top-level admin menu renamed to *Nemvo Share* (was *Shares*); menu slug `nemvo-share` unchanged, the submenus are unchanged. Docs and texts that name a menu path use *Nemvo Share*.

### 1.0.3

- The files table's column `stored` is now `stored_name`: `STORED` is a reserved word in MySQL 5.7+ (MariaDB accepts it), so on MySQL the table was never created. `Install::create_tables()` renames the column where it exists (`DB_VERSION` 2) and records the schema version only when every table and column is there; otherwise it keeps the database error in `nemvo_share_db_error` (admin notice on the plugin's screens and the Plugins screen, Site Health test `nemvo_share_database`) and retries after 5 minutes (`nemvo_share_db_retry` transient).
- File types: `Shares::allow_file()` accepts only `Shares::allowed_types()` (see Security); the drop zone says so and the file picker's `accept` lists the extensions.
- Storage stays in the uploads folder: `NEMVO_SHARE_STORAGE` is no longer read (Settings and Site Health explain how to move files from it), `Storage::base_url()` no longer looks at `ABSPATH`, and the probe's `outside` result is gone (the stored probe is reset on upgrade).
- The Shares menu has no fixed position, so it sits below WordPress's own items.
- Readme: the description and FAQ say precisely when the web server itself refuses direct requests. Tested up to 7.2.

### 1.0.2

- Titles are cut to `Shares::TITLE_MAX` (200 characters, the editor's `maxlength`) in `Shares::create()` and `Shares::update()`, so requests that bypass the form and WP-CLI can't exceed the 255-character column: `wpdb` refuses the whole row then, so creating failed and an update silently dropped every change of that save.
- The editor's custom expiry goes through `Admin::expiry_from_local()`: only real dates (`checkdate()`, from 1970) and times; anything else gets the new "Enter a valid expiry date and time." notice (`nemvo_share_msg=baddate`) instead of being moved to another day.
- `wp nemvo-share create --expires=` refuses dates in the past and dates WordPress can't store (more than four-digit years).
- `Shares::query()` returns at most 1,000 rows per page.
- The release workflow's WordPress.org job deploys the unpacked release zip instead of the `nemvo-share/` folder.

### 1.0.1

- The title of a password-protected share is hidden until the password is entered (page heading, `<title>`, download form); the page says "Protected share" instead.
- Privacy: the IP hash kept with password attempts is removed after 15 minutes, as the privacy text says; privacy text, readme and README corrected.
- Settings can be saved by users who get access through the `nemvo_share_capability` filter (`option_page_capability_nemvo_share`).
- Many wrong passwords for one share answer 429 instead of `sleep()`ing.
- REST hardening: upload routes are left out of the public REST index, and anonymous requests get 401 before any parameter checks.
- New `nemvo_share_allow_file` filter.
- Rewrite rules are flushed only when the share page changes (plus a daily check) and removed on deactivation.
- Site Health uses the storage check from the last day.
- Uninstall handles multisite and removes the "shares per page" screen option; `Storage::path()` accepts only generated names; admin notice arguments renamed to `nemvo_share_msg`/`nemvo_share_count`.
- Requires WordPress 6.3 (block API version 3).
- PHPCS (WordPress + PHPCompatibilityWP) clean and in CI; Plugin Check without warnings.

### 1.0.0

First release: notes and files through secret links, with optional passwords, expiry, burn after reading and automatic deletion, encrypted storage, chunked uploads with progress, a theme-friendly share page, activity log, Site Health checks and WP-CLI commands.

## License

[MIT](nemvo-share/LICENSE).

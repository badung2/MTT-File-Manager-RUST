# Upstream browser-based application updates

BD Explorer's standard and no-update distribution builds omit the entire
`online-updates` feature. The existing preference is not read or deleted.
The settings section, search result, notification, download link, and network
check are absent. The following describes the retained upstream implementation
only, when a developer explicitly enables `online-updates` outside distribution
builds.

## Release requirements

- Publish a normal, non-draft GitHub release in the official repository.
- Use a semantic version tag, optionally prefixed with `v`.
- The application checks only the latest normal release and notifies only when
  its version is newer. It does not select, download, or execute release assets.
- **Download update** opens the official release page in the default browser;
  the user chooses an installer and runs it manually.
- See [variant build instructions](VARIANTS.md). Publish the standard installer as
  `MTT-File-Manager-Setup-<version>.exe`. Existing integrated-updater clients require
  this asset name and GitHub's SHA-256 digest to perform their final integrated
  upgrade; after upgrading, future downloads and installation are manual.

## Behavior and trust

Startup checking defaults to enabled and can be disabled in **Settings > About**.
The existing startup-check preference is retained. The old automatic-install
preference is not read or acted upon, and no preference data is deleted.

Only release metadata is requested over HTTPS without credentials. The release
page URL is constructed from the official repository and a validated version tag,
not taken from arbitrary response URLs. Notes retain the existing Markdown
renderer, with HTML execution and automatic image/network loading disabled.

Opening the release page does not close MTT, stop file operations, request
elevation, start an installer, or reopen the application. Installation is manual.
No updater executable is built or bundled; any old helper from a previous
installation is left untouched and is not invoked.

## Manual Windows validation

1. Run an explicitly enabled upstream development build and confirm
   **Settings > About** shows startup/manual checks without automatic install.
2. Check against a newer normal release. Confirm the notes and version appear;
   no browser opens automatically.
3. Click **Download update**. Confirm the browser opens the matching official
   release page and MTT remains running.
4. Click **Later**. Confirm no installer or helper starts and release details can
   be reopened.
5. Confirm startup-check preferences persist across restarts. A previously saved
   automatic-install setting must not cause a download or installation.
6. Confirm network errors leave the UI responsive and permit a later retry.
7. Test both BD Explorer distribution editions with a previously saved
   `updates_check_on_startup=true`: all update controls and the network
   client are absent, and the saved preference remains untouched.

Use `installer/tests/test_update_variants.ps1` to validate packaging without
installing MTT. Scan the exact final installer and record its hash;
this change does not guarantee a particular antivirus result.

## Uninstall after a VM downgrade test

Inno Setup accumulates uninstall actions across installations. The existing
folder-restoration action uses a guarded script with the SHA-256 of the packaged
application. It runs maintenance only if the installed executable still matches;
the native installer restoration remains available on mismatch. This protection
and its existing RunOnceId are unchanged by the browser-based update flow.

# Installer editions

BD Explorer's standard and no-update editions both omit upstream update checks.
The legacy variant names and installer filename suffixes remain for compatibility.
Existing update preferences are preserved but not read by either edition.

## Cargo feature

`online-updates` is not enabled by default. Its existing guards omit update
state, network client, release-note renderer, settings/search, commands and
dialogs from BD Explorer distribution builds. The legacy upstream feature and
its optional dependencies (`reqwest`, `semver`) remain available for explicitly
requested upstream development builds, not BD Explorer packages. Both editions
use `egui_commonmark` in the text viewer and preview panel, with external image
and HTTP loaders disabled. Neither edition builds or packages `mtt-updater.exe`.

```powershell
# Standard BD Explorer edition (default features, no upstream updates).
cargo build --release --workspace --locked

# Equivalent no-update edition; keep filesystem watching enabled.
cargo build --release --workspace --locked --no-default-features --features notify-watcher
```

Use the installer script below for release packaging, rather than packaging
arbitrary binaries from the shared `target/release` directory.

## Build installers

Run from the repository root with the usual Rust, native-library, Inno Setup,
and runtime DLL prerequisites available:

```powershell
# Standard edition (equivalent to -Variant Standard).
.\installer\build_installer.ps1

# No-update edition only.
.\installer\build_installer.ps1 -Variant NoUpdate

# Both installers, sequentially, from this source tree.
.\installer\build_installer.ps1 -Variant Both
```

The script uses separate Cargo target directories:

- Standard: `target/installer-browser-updates/release`
- No-update: `target/installer-no-update/release`

Each directory receives the verified PDFium runtime staged from `target/release`. The Korean fork installer intentionally omits the separately available libmpv runtime. See [VIDEO-RUNTIME.md](VIDEO-RUNTIME.md); existing user-supplied DLLs are left in place. PDFium hash checks remain mandatory.
The installer no longer builds or registers a signed MSIX package or Explorer
command DLL. Obsolete integration files are removed during installation; no MSIX
registration or unregistration scripts are packaged or executed.
An inert `RunOnceId` override prevents older uninstall logs from invoking the
removed package-cleanup script during a later uninstall.

The script passes the selected build directory to Inno Setup. Neither package
includes a helper, even if an unrelated helper exists elsewhere.
`-SkipBuild` requires a build of the same edition that passed the path check.
It rechecks executable and DLL hashes and scans the binaries again. Run without
`-SkipBuild` after source changes and the first time you use the path check.

### Local paths in release binaries

For installer builds, the script remaps the profile, Cargo home and repository
prefixes in Rust output and trims native source paths with MSVC. Before starting
Inno Setup it checks both executables for those prefixes in UTF-8 and UTF-16LE.
If a compiler leaves a prefix in place, packaging stops. This check covers the
specified paths only. Keep the Cargo target directories and build logs private.

The script scopes `CARGO_ENCODED_RUSTFLAGS` and `_CL_` to the Cargo invocation.
Cargo gives the encoded flags precedence over `rustflags` in configuration files.
Pass any required additional compiler options through `RUSTFLAGS` or
`CARGO_ENCODED_RUSTFLAGS`. Ordinary Cargo builds are unchanged.

### Installer files

Outputs in `installer/output`:

- `MTT-File-Manager-Setup-<version>.exe`
- `MTT-File-Manager-Setup-<version>-no-update.exe`

Both installers use the same application identity and installation location.
Only one edition is installed at a time. Existing update preferences are left
untouched when switching; neither edition reads or acts on them.
The previous automatic-install preference is ignored, not erased. Both editions
remove `mtt-updater.exe` left in the application directory by older installations;
neither edition builds, packages, or invokes it. The standard target directory keeps its legacy name, but `-SkipBuild` rejects
manifests created before upstream update checks were disabled. The standard installer
retains its original asset name so already-installed integrated updaters can
find this release.

## Validation and release hashes

```powershell
cargo check --workspace --all-targets --locked
cargo check --workspace --all-targets --locked --no-default-features --features notify-watcher
.\installer\tests\test_build_paths.ps1
.\installer\tests\test_update_variants.ps1
.\installer\tests\test_retired_cleanup.ps1
```

The installer test uses temporary stand-in files and directs both compiler
checks to the temporary directory. Inno Setup cleans its output directory even
with `/O-`, so the test must always override `OutputDir`.
The retired-cleanup test runs minimal installers only inside its temporary
directory, without registering an installed application or creating services.
It checks missing files, repeated installation, removal of retired files, and
suppression of the obsolete command retained in an earlier uninstall log.

Rebuilding changes the artifact hashes. Recompute SHA-256 values and scan the
exact final installers before referring to their results in release notes.
`SHA256SUMS-0.2.9.txt` identifies the already-prepared v0.2.9 files only, not future
rebuilds. Renaming an existing installer does not change its hash.

### Search service lifecycle and data

Setup uses the system Program Files product directory and requires elevation only for installation and removal. Before replacing any files, it rejects reparse points, unsafe owners/writable ACLs, and differently configured services using the same name. It starts the verified LocalSystem service and requires its running status. Setup reports a failure if registration or start fails. The Start Menu application runs normally under the user's account. An uninstall removes the verified service but retains user preferences and search-cache files; a subsequent fresh registration regenerates recognized cache files. Unexpected files in the cache cause a safe refusal, not recursive deletion.

The public fork builds against Inno Setup 6.5+ with Korean and existing upstream installer languages. It does not package Microsoft icon artwork. Shortcuts use the machine's local Explorer icon.

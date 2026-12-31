# Argus embedded-window patch (AGPL-3.0-or-later)

The patch modifies Argus v0.10.1, commit
`f5dcdf717a2207e322218ed03a403c9b4dbb54e8`, and its modified Argus portions
are provided under the upstream AGPL-3.0-or-later license, not the BD Explorer
repository's Apache-2.0 license. See the [upstream license](https://github.com/Ray-lea/Argus/blob/f5dcdf717a2207e322218ed03a403c9b4dbb54e8/LICENSE).
The embedded flag hides only the duplicate title chrome, separate About tab, and automatic portable download notice; the original legal notices remain directly accessible in Settings. The installer contains the full corresponding modified source, upstream
license, notices, build inputs, and modified-build record.

Run `installer/stage-argus.ps1` on Windows x64 with the required toolchain
before building and packaging BD Explorer's installer. It verifies the
exact original and patched source trees, builds the standalone Argus EXE, and
records the binary SHA-256. The BD Explorer release build must receive that
same digest via `BD_EXPLORER_EMBEDDED_ARGUS_SHA256`. No third-party binary
is accepted under the new mode without an exact compiled-in digest.

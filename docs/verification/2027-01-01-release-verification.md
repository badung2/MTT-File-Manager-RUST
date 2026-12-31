# BD Explorer Windows release verification — 2027-01-01 (KST)

## Immutable build and packages

- Product/proof snapshot: `b7d559da9864fce8e04d3daa798e6aca9b81e2cf` (tree `84b392f9b74a5790acdcf5f8bdba7e42415a34af`).
- Build CI commit: `8597e00fa4818d4df30415b99d0416e06edff592`; [run 52980804726](https://github.com/badung2/MTT-File-Manager-RUST/actions/runs/52980804726).
- Application SHA-256: `7f41f35e016e4645d6ad3d13d952e3a2bcb6c74b133297574112ebd9a9bc8a67`.
- Setup, artifact 18338392109: 66,435,682 bytes; SHA-256 `eeda75db8c447c6230a4c11fdc840310e8320d9f5e2adb0c39e31458635d6d2b`.
- Single-file portable, artifact 18337409510: 30,553,088 bytes; SHA-256 `950b7ac82615cf6301e413f22b455df2d61020470e6649a38f8d3497e5525006`. No Argus binary is bundled in the portable package.
- Setup includes the independently executing pinned Argus binary, SHA-256 `9495514a9b65b47d75745a559a534586778f04a621d057ac6b96060af8831344`, with its corresponding source archive, SHA-256 `d2ca735e17bd2f2e8f6607bcdfb42eecb8c187a48e47f3b723ebef11198a5d42`, license and third-party notices. Stage reused the previously verified modified Argus tree `77e61b2318299a102eeade58c595d0e0195c38ae`.
- Release jobs4 took 2,096.991 s. Workspace tests: 6,187 passed, 26 existing baseline failures, 81 ignored; no newly failing test. No claim that the workspace CI is green.

## Actual Windows evidence

The build run passed package, portable, native/styled context menus and favorites, mode persistence, indexed and recursive searches, bounded source previews, selection, per-folder column sizes, protected install/upgrade/uninstall, exact Argus lifecycle, resident/hidden startup and registration. The final artifact-only [run 52987694292](https://github.com/badung2/MTT-File-Manager-RUST/actions/runs/52987694292) retested the exact application and Setup hashes without rebuilding. Sidebar job 164062183669 passed all three heights, zero stray hover pixels, actual final child and second-drive navigation.

Opening job 164062183058 recorded eight actual opening cases with no solid-black frames and eight exact, physically selected, singleton file copies. Ordinary animation-enabled openings had genuine nonblank intermediate frames; OS-disabled motion did not. First real content (ms): resident 306.8, repeat after rapid close 322.6, physical shortcut 739.2, repeat after hidden login 342.0, OS-disabled resident 347.3. The settled ON/OFF screenshot match was 92.61%, above the existing 85% guard; paired first-content difference was -5.27 ms with 95.09 ms tolerance. Independent replay of the immutable screenshot/capture JSON and runtime log also checked all remaining baseline timing guards, actual native foreground and same resident HWND/PID.

The opening CI job is **not green**. Its strict parser admitted only the worker-first deadline fallback variant. On the first hidden-login reopen, the real native timer expired 569 ms after cloak, cancelling the pending worker before a separate completion-release log could be produced. The later worker completion recorded GPU/DWM not ready and no DWM wait; actual same maximized window was visible, uncloaked, fully opaque at 621.6 ms, with native foreground and file copy verified. No animation occurred on that one bounded fail-open path, deliberately prioritizing an opaque usable window. No additional gate timed out. The earlier actual worker-first fallback was 553 ms. The proof-only parser correction recognizes these two exact first-hidden-only log paths, rejects timer fallback in ordinary stages, retains zero-black, native geometry, foreground, actual input, and timing requirements, and was replay-checked against the archived real traces. No additional live CI run or application rebuild was performed after that parser correction.

Actual evidence artifacts: 18339482839 (opening retry), 18339845415 (sidebar retry), 18338850940 (earlier opening trace). Verification scripts and this record are not a claim of identical timings on different machines. No public GitHub Release was created.

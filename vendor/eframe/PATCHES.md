# Experimental hidden root rendering (isolated 1Hz diagnostic)
Upstream eframe 0.35.0, exact crates.io archive SHA-256
8dc8234e2f681b2afd2b2e8c332fa614de2fddbdcb28d0acf5c420449682ea90.
Original code licensed MIT OR Apache-2.0. Only the native WGPU integration
has been changed: the host explicitly opts in for a single ordinary native
invisible root, and its scheduled one-Hz pass uses the real UI and renderer.
It never claims native visibility, does not send hidden platform output or
first-frame auto-show, and falls back to the original fresh-readiness gate.
This is a diagnostic-only candidate, not a default or stable release.

Owner-cloak diagnostic: the app-controlled native-visible but logically hidden root retains the former render hold. Only the opted-in, single-root bounded probe may run a verified UI paint pass; no auxiliary viewport, input or platform output while held.

# Native glyph rasterizer hook

Upstream: `epaint` 0.35.0, from crates.io, source commit
`6f15dc0e16b26edce1fc2a05212eaf7e749c1d05`. The upstream dual MIT / Apache-2.0
license texts are included unchanged.

This patch is isolated to three text module source files. The application may
register a process-wide, thread-safe function pointer before creating its UI:

```rust
use epaint::text::{
    NativeGlyphMask, NativeGlyphRequest, install_native_glyph_rasterizer,
    invalidate_native_glyph_atlases,
};

fn raster(request: NativeGlyphRequest<'_>) -> Option<NativeGlyphMask> {
    // Validate the exact registered face name and index before using glyph ID.
    // Query platform mask rasterizer at request.physical_size / subpixel_x.
    // Unsupported fonts, glyphs and failures return None.
    None
}
assert!(install_native_glyph_rasterizer(raster));
```

This retains the upstream shaping, metrics, Galley layout, wrapping, truncation,
selection, caret, IME and mesh generation. The callback runs only on a glyph
allocation cache miss, for default variation coordinates; other axis locations
fall back to the original renderer. Each native mask's signed baseline-relative
bounds and exact coverage bytes are written to the atlas without applying
additional gamma. Dimensions, offsets and buffer lengths are checked; malformed
masks fall back to the original renderer. CJK and non-CJK cache entries are
distinct when a callback is installed, even if their fractional bins match.

The optional RGB coverage is **not** independently blended by upstream epaint.
It must remain unset unless a cooperating renderer explicitly recognizes and
composites the independent channel masks. Ordinary alpha blending, transparent
surfaces and unknown color/monitor geometry should use grayscale coverage.
A callback must not use unrelated face files or claim non-default variation
coordinates, as the glyph ID must map to exactly the font loaded by epaint.

Call `invalidate_native_glyph_atlases()` then request repaint when native
render settings change. Every Fonts instance recreates its atlas and Galley
cache in its next begin_pass, alongside the existing recreation conditions.
Registration also increments this generation. No callback and no invalidation
leaves the upstream rasterizer and texture math unchanged.

fn main() {
    cc::Build::new().cpp(true).file("glyph.cpp").flag("/EHsc").compile("mtt_glyph_probe");
    for lib in ["dwrite", "d2d1", "windowscodecs", "ole32"] { println!("cargo:rustc-link-lib={lib}"); }
}

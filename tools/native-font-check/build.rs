fn main() {
    cc::Build::new()
        .cpp(true)
        .std("c++17")
        .flag("/utf-8")
        .file("../../src/ui/fonts/native/glyphs.cpp")
        .compile("mtt_native_text");
    for library in ["dwrite", "d2d1", "windowscodecs", "ole32", "user32"] {
        println!("cargo:rustc-link-lib={library}");
    }
}

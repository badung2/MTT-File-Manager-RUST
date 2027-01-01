fn main() {
    #[cfg(target_os = "windows")]
    {
        let mut resource = winresource::WindowsResource::new();
        resource.set("FileDescription", "BD Explorer Search Service");
        resource.set("ProductName", "BD Explorer");
        resource.set("CompanyName", "BD Explorer");
        resource.set("OriginalFilename", "BDExplorerSearchService.exe");
        resource.set("InternalName", "BDExplorerSearchService");
        resource
            .compile()
            .expect("Failed to compile search service version resources");
    }
}

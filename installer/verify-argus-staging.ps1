# Inno never receives an unchecked Argus executable or a bundle without source.
function Get-VerifiedArgusBundle([string]$Directory) {
    $bundle = (Resolve-Path -LiteralPath $Directory -ErrorAction Stop).Path
    foreach ($name in @('Argus.exe','Argus-0.10.1-source.zip','LICENSE.txt','THIRD-PARTY-NOTICES.txt')) {
        if (-not (Test-Path -LiteralPath (Join-Path $bundle $name) -PathType Leaf)) {
            throw "Argus bundle input missing: $name"
        }
    }
    if ((Get-FileHash -LiteralPath (Join-Path $bundle 'Argus.exe') -Algorithm SHA256).Hash -ne
        '812d1f60254ccd0c14a24a18b55605aa0f109dde2b6a08b99feb15e0d8238a54') {
        throw 'Argus x64 EXE SHA-256 mismatch.'
    }
    return $bundle
}

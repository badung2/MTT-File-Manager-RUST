# Stage the exact upstream Windows x64 portable EXE and its matching source.
param([Parameter(Mandatory=$true)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$version = '0.10.1'
$commit = 'f5dcdf717a2207e322218ed03a403c9b4dbb54e8'
$tree = '5c9404cf9dc8997be341924fd0af9093b64fb7a3'
$expected = '812d1f60254ccd0c14a24a18b55605aa0f109dde2b6a08b99feb15e0d8238a54'
$upstream = 'https://github.com/Ray-lea/Argus'
$destination = (New-Item -ItemType Directory -Path $OutputDirectory -Force).FullName
$scratch = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('mtt-argus-src-' + [Guid]::NewGuid().ToString('N')))).FullName

try {
    $exe = Join-Path $scratch 'Argus.exe'
    curl.exe --fail --location --retry 2 --connect-timeout 15 --max-time 180 --output $exe "$upstream/releases/download/v$version/Argus_${version}_x64.exe"
    if ($LASTEXITCODE -ne 0) { throw 'Argus portable download failed.' }
    if ((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -ne $expected) {
        throw "Argus $version portable EXE SHA-256 mismatch."
    }

    $source = Join-Path $scratch 'source'
    git -c core.autocrlf=false clone --quiet --depth 1 --branch "v$version" "$upstream.git" $source
    if ($LASTEXITCODE -ne 0) { throw 'Argus matching source checkout failed.' }
    $actualCommit = git -C $source rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $actualCommit -cne $commit) { throw 'Unexpected Argus source commit.' }
    $actualTree = git -C $source rev-parse 'HEAD^{tree}'
    if ($LASTEXITCODE -ne 0 -or $actualTree -cne $tree) { throw 'Unexpected Argus source tree.' }
    if ((git -C $source ls-tree -r HEAD) -match '^160000 ') { throw 'Argus source now requires submodule contents.' }
    if ($LASTEXITCODE -ne 0) { throw 'Unable to check Argus source for submodules.' }

    $pawnSource = Join-Path $source 'crates/argus-service/vendor/pawnio/source-0.2.12.tar.gz'
    if ((Get-FileHash -LiteralPath $pawnSource -Algorithm SHA256).Hash -ne
        'acceb8c303da50b190df6efce0a7cac94cba967723424a965ba39862f1c4617e') {
        throw 'Bundled PawnIO.Modules source SHA-256 mismatch.'
    }

    $archive = Join-Path $scratch "Argus-$version-source.zip"
    git -C $source archive --format=zip "--prefix=Argus-$version/" "--output=$archive" $commit
    if ($LASTEXITCODE -ne 0) { throw 'Argus source archive failed.' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        foreach ($entry in @('LICENSE','THIRD-PARTY-NOTICES.txt','Cargo.lock','Cargo.toml','.rust-version',
            'scripts/build.mjs','src-gpui/Cargo.toml','vendor/gpui/Cargo.toml',
            'crates/argus-service/vendor/pawnio/source-0.2.12.tar.gz',
            '.github/workflows/signing.yml','docs-en/development/environment.md')) {
            if ($null -eq $zip.GetEntry("Argus-$version/$entry")) {
                throw "Argus source archive missing: $entry"
            }
        }
    } finally {
        $zip.Dispose()
    }

    Copy-Item -LiteralPath $exe, $archive -Destination $destination -Force
    Copy-Item -LiteralPath (Join-Path $source 'LICENSE') -Destination (Join-Path $destination 'LICENSE.txt') -Force
    Copy-Item -LiteralPath (Join-Path $source 'THIRD-PARTY-NOTICES.txt') -Destination $destination -Force
    Write-Host "Argus $version x64 EXE and source verified against $commit."
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}

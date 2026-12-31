# Distribution-only guard. The retained Rust upstream client uses these fixed
# ASCII literals; reject old update-enabled executables before repackaging.
function Assert-BdNoUpstreamUpdateClient([string]$Executable) {
    $needles = @(
        'https://api.github.com/repos/MTTamurex/MTT-File-Manager-RUST/releases/latest',
        'https://github.com/MTTamurex/MTT-File-Manager-RUST/releases/tag/'
    )
    [int]$overlap = 0
    foreach ($needle in $needles) { $overlap = [Math]::Max($overlap, $needle.Length) }
    $stream = [IO.File]::OpenRead($Executable)
    $buffer = [byte[]]::new(1MB + $overlap)
    $keep = 0
    try {
        while (($read = $stream.Read($buffer, $keep, 1MB)) -gt 0) {
            $size = $keep + $read
            $block = [Text.Encoding]::ASCII.GetString($buffer, 0, $size)
            foreach ($needle in $needles) {
                if ($block.Contains($needle)) {
                    throw 'BD Explorer package contains an upstream update endpoint. Rebuild with the default update-free features.'
                }
            }
            $keep = [Math]::Min($size, $overlap)
            [Array]::Copy($buffer, $size - $keep, $buffer, 0, $keep)
        }
    } finally { $stream.Dispose() }
}

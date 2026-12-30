$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName WindowsBase,PresentationCore,PresentationFramework
$snips = @(
  @('인터페이스 글꼴',14.0),
  @('Windows에 설치된 글꼴을 사용합니다. 새 글꼴 설치 후 앱을 다시 시작하세요.',12.5),
  @('이 글꼴의 글자 크기 · 넓이 · 길이 · 높이 · ㅣ· ㅏ· 밝기',12.5),
  @('글꼴마다 별도로 저장됩니다. 아이콘이나 문서 크기는 바뀌지 않습니다.',12.5),
  @('Nexon  Program Files  파일명 한글  I l i  12345',13.0)
)
$out = New-Item -Path out-native -ItemType Directory -Force
$ko = [System.Globalization.CultureInfo]::new('ko-KR')
$left = [System.Windows.FlowDirection]::LeftToRight
$fonts = @('Segoe UI Variable Text', 'Segoe UI', 'Malgun Gothic')
foreach ($font in $fonts) {
  $typeface = [System.Windows.Media.Typeface]::new($font)
  $glyphType = $null
  $hasGlyphTypeface = $typeface.TryGetGlyphTypeface([ref]$glyphType)
  Write-Host "Native font: $font, installed=$hasGlyphTypeface"
  if (-not $hasGlyphTypeface) { continue }
  foreach ($dpi in 1.0,1.25,1.5) {
    $canvas = [Windows.Media.DrawingVisual]::new()
    [Windows.Media.TextOptions]::SetTextRenderingMode($canvas, [Windows.Media.TextRenderingMode]::Grayscale)
    [Windows.Media.TextOptions]::SetTextFormattingMode($canvas, [Windows.Media.TextFormattingMode]::Display)
    $g = $canvas.RenderOpen()
    $g.DrawRectangle([Windows.Media.Brushes]::White, $null, [Windows.Rect]::new(0,0,700,145))
    for ($i=0;$i -lt $snips.Count;$i++) {
      $text = [Windows.Media.FormattedText]::new(
        $snips[$i][0],
        $ko,
        $left,
        $typeface,
        [double]$snips[$i][1],
        [Windows.Media.Brushes]::Black,
        $null,
        [Windows.Media.TextFormattingMode]::Display,
        $dpi
      )
      $g.DrawText($text, [Windows.Point]::new(8,8 + 25*$i))
    }
    $g.Close()
    $target = [Windows.Media.Imaging.RenderTargetBitmap]::new(
      [int][Math]::Ceiling(700*$dpi), [int][Math]::Ceiling(145*$dpi),
      96*$dpi, 96*$dpi, [Windows.Media.PixelFormats]::Pbgra32
    )
    $target.Render($canvas)
    $enc = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($target))
    $f = [IO.File]::Open((Join-Path $out.FullName "$($font.ToLower().Replace(' ','-'))-$dpi.png"), [IO.FileMode]::Create)
    try { $enc.Save($f) } finally { $f.Dispose() }
  }
}

<#
.SYNOPSIS
    Draws an app icon (MAT-T704): a rounded square in the app's colour with a glyph that says what the app does, written
    as icon.ico (256 PNG frame plus 128, 64, 48, 32, 24 and 16 DIB frames), icon.png (256) and icon-1024.png (Unity).

.DESCRIPTION
    Every size is drawn from vectors at that size, not scaled down from the 256, so 16 and 24 stay sharp. The glyph sits
    on its own layer: holes are cut through it and it casts a soft shadow onto the background. Glyphs are drawn on a
    256-unit grid. Nothing is downloaded; System.Drawing only.

.PARAMETER Glyph       One of the names in $Glyphs below, or 'text' to draw -Text.
.PARAMETER Color       The background, '#RRGGBB'. Its top is lightened and its bottom darkened unless -Color2 gives the bottom.
.PARAMETER Color2      Optional bottom colour of the background gradient.
.PARAMETER GlyphColor  The glyph's colour (default white).
.PARAMETER Accent      A second glyph colour some glyphs use (flame core, anvil spark, eye pupil); defaults to -GlyphColor.
.PARAMETER Text        The initials for -Glyph text.
.PARAMETER OutDir      Where the three files go (created if missing).
.PARAMETER Force       Overwrite an icon.ico that is already there.

.EXAMPLE
    .\make-app-icon.ps1 -Glyph clock -Color '#3949AB' -OutDir D:\Projects\MindAttic\MindAttic.Scheduler\assets
#>
param(
    [Parameter(Mandatory)][string]$Glyph,
    [Parameter(Mandatory)][string]$Color,
    [string]$Color2,
    [string]$GlyphColor = '#FFFFFF',
    [string]$Accent,
    [string]$Text,
    [Parameter(Mandatory)][string]$OutDir,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function ConvertTo-Color([string]$hex) { [Drawing.ColorTranslator]::FromHtml($hex) }
function Get-Shade([Drawing.Color]$c, [double]$f) {
    # f > 0 mixes toward white, f < 0 toward black.
    $t = if ($f -ge 0) { 255 } else { 0 }; $a = [Math]::Abs($f)
    [Drawing.Color]::FromArgb(255, [int]($c.R + ($t - $c.R) * $a), [int]($c.G + ($t - $c.G) * $a), [int]($c.B + ($t - $c.B) * $a))
}

$bgTop = Get-Shade (ConvertTo-Color $Color) 0.18
$bgBottom = if ($Color2) { ConvertTo-Color $Color2 } else { Get-Shade (ConvertTo-Color $Color) -0.22 }
$fgColor = ConvertTo-Color $GlyphColor
$acColor = if ($Accent) { ConvertTo-Color $Accent } else { $fgColor }

function New-Canvas([int]$s) {
    $b = New-Object Drawing.Bitmap $s, $s, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($b)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
    $g.TextRenderingHint = 'AntiAliasGridFit'; $g.Clear([Drawing.Color]::Transparent)
    $b; $g
}

function New-RoundRect([double]$x, [double]$y, [double]$w, [double]$h, [double]$r) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $d = 2 * $r
    $p.AddArc($x, $y, $d, $d, 180, 90); $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90); $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure(); $p
}

# Glyph drawing context: $g is the glyph layer in 256 units, Fill/Line draw in the glyph colour (or the accent with -A),
# Cut/CutLine clear through the layer.
function Pen-Of([Drawing.Color]$c, [double]$w) {
    $p = New-Object Drawing.Pen $c, $w
    $p.StartCap = 'Round'; $p.EndCap = 'Round'; $p.LineJoin = 'Round'; $p
}
function Fill($shape, [switch]$A) {
    $br = New-Object Drawing.SolidBrush ($(if ($A) { $acColor } else { $fgColor }))
    if ($shape -is [Drawing.Drawing2D.GraphicsPath]) { $g.FillPath($br, $shape) } else { $g.FillPolygon($br, [Drawing.PointF[]]$shape) }
}
function Cut($shape) {
    $g.CompositingMode = 'SourceCopy'
    $br = New-Object Drawing.SolidBrush ([Drawing.Color]::Transparent)
    if ($shape -is [Drawing.Drawing2D.GraphicsPath]) { $g.FillPath($br, $shape) } else { $g.FillPolygon($br, [Drawing.PointF[]]$shape) }
    $g.CompositingMode = 'SourceOver'
}
function Line([double]$w, [double[]]$pts, [switch]$A, [switch]$Clear) {
    $c = if ($Clear) { [Drawing.Color]::Transparent } elseif ($A) { $acColor } else { $fgColor }
    if ($Clear) { $g.CompositingMode = 'SourceCopy' }
    $g.DrawLines((Pen-Of $c $w), (Get-Points $pts))
    $g.CompositingMode = 'SourceOver'
}
function Get-Points([double[]]$xy) { for ($i = 0; $i -lt $xy.Count; $i += 2) { New-Object Drawing.PointF $xy[$i], $xy[$i + 1] } }
function Ellipse([double]$x, [double]$y, [double]$w, [double]$h) { $p = New-Object Drawing.Drawing2D.GraphicsPath; $p.AddEllipse($x, $y, $w, $h); $p }
function Circle([double]$cx, [double]$cy, [double]$r) { Ellipse ($cx - $r) ($cy - $r) (2 * $r) (2 * $r) }
function Ring([double]$cx, [double]$cy, [double]$r, [double]$w, [switch]$A, [switch]$Clear) {
    $c = if ($Clear) { [Drawing.Color]::Transparent } elseif ($A) { $acColor } else { $fgColor }
    if ($Clear) { $g.CompositingMode = 'SourceCopy' }
    $g.DrawEllipse((Pen-Of $c $w), $cx - $r, $cy - $r, 2 * $r, 2 * $r)
    $g.CompositingMode = 'SourceOver'
}
function Poly([double[]]$xy) { [Drawing.PointF[]](Get-Points $xy) }
function Star([double]$cx, [double]$cy, [double]$ro, [double]$ri, [int]$n = 5) {
    $pts = for ($k = 0; $k -lt 2 * $n; $k++) {
        $r = if ($k % 2) { $ri } else { $ro }; $a = -[Math]::PI / 2 + $k * [Math]::PI / $n
        $cx + $r * [Math]::Cos($a); $cy + $r * [Math]::Sin($a)
    }
    Poly $pts
}
function Rotated([double]$deg, [scriptblock]$draw) {
    $state = $g.Save(); $g.TranslateTransform(128, 128); $g.RotateTransform($deg); $g.TranslateTransform(-128, -128)
    & $draw; $g.Restore($state)
}

$Glyphs = @{
    phone    = {   # an emulated handset with a play button
        $p = New-RoundRect 78 34 100 188 22; Fill $p
        Cut (New-RoundRect 92 58 72 136 6)
        Fill (Poly 112, 98, 112, 154, 150, 126)
        Cut (Circle 128 209 7)
    }
    anvil    = {   # an anvil with a spark
        Fill (Poly 34, 88, 206, 88, 206, 120, 172, 124, 156, 146, 156, 166, 184, 172, 186, 196, 70, 196, 72, 172, 100, 166, 100, 146, 84, 128, 34, 108)
        Fill (Star 186 52 26 9 4) -A
    }
    gamepad  = {   # a controller
        Fill (New-RoundRect 34 82 188 92 46)
        Fill (Ellipse 30 110 72 92); Fill (Ellipse 154 110 72 92)
        Cut (New-RoundRect 68 120 48 14 3); Cut (New-RoundRect 85 103 14 48 3)
        Cut (Circle 166 112 10); Cut (Circle 188 134 10); Cut (Circle 166 156 10); Cut (Circle 144 134 10)
    }
    ant      = {   # an ant, side on
        Line 9 (60, 92, 44, 58, 58, 38); Line 9 (68, 90, 70, 54, 90, 40)
        Line 10 (108, 122, 82, 160, 70, 196); Line 10 (118, 126, 112, 166, 116, 200); Line 10 (126, 122, 150, 160, 162, 196)
        Fill (Circle 66 104 24); Fill (Ellipse 90 96 50 42); Fill (Ellipse 134 92 96 76)
    }
    film     = {   # a film strip with play
        Fill (New-RoundRect 40 54 176 148 14)
        foreach ($x in 54, 88, 122, 156, 190) { Cut (New-RoundRect $x 64 14 14 3); Cut (New-RoundRect $x 178 14 14 3) }
        Cut (New-RoundRect 54 90 148 76 6)
        Fill (Poly 112, 102, 112, 154, 156, 128)
    }
    upload   = {   # an arrow going up off a base
        Fill (Poly 128, 34, 198, 106, 154, 106, 154, 168, 102, 168, 102, 106, 58, 106)
        Fill (New-RoundRect 50 186 156 26 13)
    }
    bell     = {   # a bell ringing
        $p = New-Object Drawing.Drawing2D.GraphicsPath
        $p.AddArc(74, 50, 108, 108, 180, 180); $p.AddLine(182, 104, 186, 150); $p.AddLine(186, 150, 206, 178)
        $p.AddLine(206, 178, 50, 178); $p.AddLine(50, 178, 70, 150); $p.CloseFigure(); Fill $p
        Fill (Circle 128 196 18); Fill (Circle 128 44 13)
        $pen = Pen-Of $fgColor 11
        $g.DrawArc($pen, 18, 60, 70, 100, 150, 60); $g.DrawArc($pen, 168, 60, 70, 100, -30, 60)
    }
    clock    = {   # a clock at ten past ten-ish
        Ring 128 128 82 20
        Line 18 (128, 128, 128, 74); Line 18 (128, 128, 168, 150)
        Fill (Circle 128 128 14)
    }
    bubble   = {   # a speech bubble whose second line is cut short
        Fill (New-RoundRect 34 48 188 128 30); Fill (Poly 70, 168, 60, 218, 118, 168)
        Cut (New-RoundRect 62 82 132 20 10); Cut (New-RoundRect 62 122 66 20 10)
    }
    key      = {   # a key
        Rotated -40 {
            Fill (Circle 74 128 50); Cut (Circle 66 128 20)
            Fill (New-RoundRect 110 116 116 24 6)
            Fill (New-RoundRect 196 132 20 34 4); Fill (New-RoundRect 166 132 18 26 4)
        }
    }
    planet   = {   # a ringed planet among stars
        Rotated -22 {
            $back = Pen-Of $fgColor 12; $g.DrawArc($back, 22, 100, 212, 56, 180, 180)
            Fill (Circle 128 128 56)
            $g.CompositingMode = 'SourceCopy'; $g.DrawArc((Pen-Of ([Drawing.Color]::Transparent) 28), 22, 100, 212, 56, 0, 180)
            $g.CompositingMode = 'SourceOver'; $g.DrawArc($back, 22, 100, 212, 56, 0, 180)
        }
        Fill (Star 48 52 16 5 4) -A; Fill (Star 206 200 13 4 4) -A
    }
    percent  = {   # a percent sign
        Ring 82 78 28 20; Ring 174 178 28 20
        Line 22 (186, 50, 70, 206)
    }
    chat     = {   # two voices at one table
        Fill (New-RoundRect 28 40 136 96 26); Fill (Poly 52, 128, 44, 168, 92, 128)
        $front = New-RoundRect 92 100 136 96 26
        $g.CompositingMode = 'SourceCopy'; $g.DrawPath((Pen-Of ([Drawing.Color]::Transparent) 22), $front); $g.CompositingMode = 'SourceOver'
        Fill $front; Fill (Poly 196, 188, 212, 224, 164, 188)
        Cut (Circle 128 148 11); Cut (Circle 160 148 11); Cut (Circle 192 148 11)
    }
    gradcap  = {   # a mortarboard
        $p = New-Object Drawing.Drawing2D.GraphicsPath
        $p.AddLine(80, 128, 80, 170); $p.AddBezier(80, 170, 104, 192, 152, 192, 176, 170); $p.AddLine(176, 170, 176, 128); $p.CloseFigure()
        Fill $p
        Fill (Poly 128, 50, 232, 100, 128, 150, 24, 100)
        Line 8 (208, 108, 208, 168); Fill (New-RoundRect 200 164 16 30 5)
    }
    puck     = {   # an air-hockey puck in motion
        Line 14 (24, 104, 70, 104); Line 14 (16, 132, 64, 132); Line 14 (28, 160, 72, 160)
        Fill (Circle 150 132 74); Ring 150 132 46 10 -Clear; Fill (Circle 150 132 18)
    }
    flame    = {   # a fire
        $p = New-Object Drawing.Drawing2D.GraphicsPath
        $p.AddBezier(128, 28, 140, 78, 204, 104, 200, 162); $p.AddBezier(200, 162, 198, 200, 168, 224, 128, 224)
        $p.AddBezier(128, 224, 88, 224, 56, 200, 56, 160); $p.AddBezier(56, 160, 56, 124, 82, 104, 92, 78)
        $p.AddBezier(92, 78, 104, 100, 106, 112, 112, 116); $p.AddBezier(112, 116, 118, 86, 116, 54, 128, 28); $p.CloseFigure()
        Fill $p
        $q = New-Object Drawing.Drawing2D.GraphicsPath
        $q.AddBezier(130, 112, 136, 146, 170, 158, 166, 188); $q.AddBezier(166, 188, 164, 208, 148, 216, 128, 216)
        $q.AddBezier(128, 216, 106, 216, 90, 204, 90, 182); $q.AddBezier(90, 182, 90, 156, 124, 140, 130, 112); $q.CloseFigure()
        Fill $q -A
    }
    sector   = {   # a field with a pocket claimed and a wisp loose
        $g.DrawRectangle((Pen-Of $fgColor 14), 44, 44, 168, 168)
        Fill (Poly 44, 44, 160, 44, 160, 112, 108, 112, 108, 212, 44, 212)
        Fill (Star 168 164 22 8 4) -A
    }
    stargyre = {   # a star at the end of a tunnel
        Ring 128 136 90 10; Ring 128 122 58 9; Ring 128 112 30 7
        Fill (Star 128 108 26 11) -A
        Fill (Poly 128, 196, 152, 232, 104, 232)
    }
    walker   = {   # a town on two legs
        Fill (Poly 128, 30, 204, 92, 52, 92)
        Fill (New-RoundRect 66 88 124 70 6)
        Cut (New-RoundRect 86 106 24 24 3); Cut (New-RoundRect 146 106 24 24 3)
        Line 16 (100, 156, 70, 190, 92, 222); Line 16 (156, 156, 186, 190, 164, 222)
    }
    cursor   = {   # a mouse pointer
        Rotated -8 { Fill (Poly 84, 34, 84, 198, 122, 162, 148, 218, 178, 206, 152, 150, 200, 150) }
    }
    moon     = {   # a moon over one night
        Fill (Circle 120 124 84); Cut (Circle 164 96 74)
        Fill (Star 198 70 16 5 4) -A
    }
    eye      = {   # a watching eye
        $p = New-Object Drawing.Drawing2D.GraphicsPath
        $p.AddBezier(20, 128, 70, 52, 186, 52, 236, 128); $p.AddBezier(236, 128, 186, 204, 70, 204, 20, 128); $p.CloseFigure()
        Fill $p; Cut (Circle 128 128 46); Fill (Circle 128 128 30) -A; Cut (Circle 140 116 9)
    }
    mountain = {   # an overworld map: hills and a sun
        Fill (Circle 184 66 24) -A
        Fill (Poly 20, 206, 96, 86, 140, 156, 168, 118, 236, 206)
    }
    castle   = {   # a castle gate
        Fill (New-RoundRect 36 78 52 138 2); Fill (New-RoundRect 168 78 52 138 2); Fill (New-RoundRect 80 118 96 98 2)
        foreach ($x in 36, 56, 76) { Fill (New-RoundRect $x 58 12 24 2) }
        foreach ($x in 168, 188, 208) { Fill (New-RoundRect $x 58 12 24 2) }
        foreach ($x in 92, 121, 150) { Fill (New-RoundRect $x 100 14 22 2) }
        $d = New-Object Drawing.Drawing2D.GraphicsPath; $d.AddArc(106, 150, 44, 44, 180, 180); $d.AddLine(150, 172, 150, 216); $d.AddLine(106, 216, 106, 172); $d.CloseFigure(); Cut $d
        Cut (New-RoundRect 56 104 12 28 6); Cut (New-RoundRect 188 104 12 28 6)
    }
    ricochet = {   # a shot bouncing between two walls
        Line 12 (28, 40, 228, 40); Line 12 (28, 216, 228, 216)
        Line 12 (36, 104, 92, 200, 150, 56, 186, 132) -A
        Fill (Circle 196 154 24)
    }
    mace     = {   # a spiked ball on a chain
        foreach ($c in @(@(58, 54), @(82, 78), @(106, 102))) { Ring $c[0] $c[1] 15 9 }
        Fill (Star 166 166 66 40 10); Fill (Circle 166 166 44)
        Cut (Circle 152 152 10)
    }
    network  = {   # a scanned network
        $pts = @(@(52, 60), @(204, 60), @(48, 192), @(208, 196), @(128, 36))
        foreach ($p in $pts) { Line 10 (128, 136, $p[0], $p[1]) }
        Line 10 (52, 60, 128, 36, 204, 60); Line 10 (48, 192, 208, 196)
        foreach ($p in $pts) { Fill (Circle $p[0] $p[1] 20) }
        Fill (Circle 128 136 30) -A
    }
    text     = {
        if (-not $Text) { throw '-Glyph text needs -Text.' }
        $p = New-Object Drawing.Drawing2D.GraphicsPath
        $p.AddString($Text, (New-Object Drawing.FontFamily 'Segoe UI'), [int][Drawing.FontStyle]::Bold, 120, (New-Object Drawing.PointF 0, 0), [Drawing.StringFormat]::GenericTypographic)
        $b = $p.GetBounds(); $k = [Math]::Min(150 / $b.Width, 130 / $b.Height)
        $m = New-Object Drawing.Drawing2D.Matrix; $m.Translate(128, 128); $m.Scale($k, $k); $m.Translate(-($b.X + $b.Width / 2), -($b.Y + $b.Height / 2))
        $p.Transform($m); Fill $p
    }
}
if (-not $Glyphs.ContainsKey($Glyph)) { throw "Unknown glyph '$Glyph'. One of: $(($Glyphs.Keys | Sort-Object) -join ', ')" }

function New-Icon([int]$s) {
    $k = $s / 256.0
    # The glyph layer, inset so it sits well inside the background; small sizes give the glyph more of the square.
    $gk = if ($s -le 32) { 0.9 } elseif ($s -le 64) { 0.82 } else { 0.76 }
    $lb, $g = New-Canvas $s
    $g.ScaleTransform($k, $k); $g.TranslateTransform(128, 128); $g.ScaleTransform($gk, $gk); $g.TranslateTransform(-128, -128)
    & $Glyphs[$Glyph]
    $g.Dispose()

    $b, $bg = New-Canvas $s
    $bg.ScaleTransform($k, $k)
    $sq = New-RoundRect 8 8 240 240 54
    $grad = New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.PointF 0, 8), (New-Object Drawing.PointF 0, 248), $bgTop, $bgBottom
    $bg.FillPath($grad, $sq)
    $bg.SetClip($sq); $bg.FillEllipse((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(26, 255, 255, 255))), -40, -150, 336, 270); $bg.ResetClip()
    $bg.DrawPath((New-Object Drawing.Pen ([Drawing.Color]::FromArgb(60, 0, 0, 0)), 2), $sq)
    $bg.ResetTransform()
    # Shadow: the layer in black at 35%, nudged down.
    $cm = New-Object Drawing.Imaging.ColorMatrix
    $cm.Matrix00 = 0; $cm.Matrix11 = 0; $cm.Matrix22 = 0; $cm.Matrix33 = 0.35
    $ia = New-Object Drawing.Imaging.ImageAttributes; $ia.SetColorMatrix($cm)
    $off = [Math]::Max(1.0, 5 * $k)
    if ($s -ge 32) { $bg.DrawImage($lb, (New-Object Drawing.Rectangle 0, ([int]$off), $s, $s), 0, 0, $s, $s, 'Pixel', $ia) }
    $bg.DrawImage($lb, 0, 0, $s, $s)
    $bg.Dispose(); $lb.Dispose()
    $b
}

# An .ico: 256 as a PNG frame, the smaller sizes as 32-bit DIBs (what every icon loader reads); same layout as
# MindAttic.Orchestrator\tools\make-icons.ps1.
function Save-Ico([string]$file) {
    $sizes = 256, 128, 64, 48, 32, 24, 16
    $frames = foreach ($s in $sizes) {
        $fb = New-Icon $s
        $ms = New-Object IO.MemoryStream
        if ($s -ge 256) { $fb.Save($ms, [Drawing.Imaging.ImageFormat]::Png) }
        else {
            $bw = New-Object IO.BinaryWriter $ms
            $maskRow = [int]([Math]::Ceiling($s / 32.0) * 4)
            $bw.Write([uint32]40); $bw.Write([int32]$s); $bw.Write([int32]($s * 2)); $bw.Write([uint16]1); $bw.Write([uint16]32)
            $bw.Write([uint32]0); $bw.Write([uint32]($s * $s * 4 + $maskRow * $s)); $bw.Write([int32]0); $bw.Write([int32]0)
            $bw.Write([uint32]0); $bw.Write([uint32]0)
            $data = $fb.LockBits((New-Object Drawing.Rectangle 0, 0, $s, $s), 'ReadOnly', [Drawing.Imaging.PixelFormat]::Format32bppArgb)
            $row = New-Object byte[] ($s * 4)
            for ($y = $s - 1; $y -ge 0; $y--) {
                [Runtime.InteropServices.Marshal]::Copy([IntPtr]($data.Scan0.ToInt64() + $y * $data.Stride), $row, 0, $row.Length)
                $bw.Write($row)
            }
            $fb.UnlockBits($data)
            $bw.Write((New-Object byte[] ($maskRow * $s)))
            $bw.Flush()
        }
        $fb.Dispose()
        , $ms.ToArray()
    }
    $fs = [IO.File]::Create($file)
    $w = New-Object IO.BinaryWriter $fs
    $w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $s = $sizes[$i]; $dim = if ($s -ge 256) { 0 } else { $s }
        $w.Write([byte]$dim); $w.Write([byte]$dim); $w.Write([byte]0); $w.Write([byte]0)
        $w.Write([uint16]1); $w.Write([uint16]32); $w.Write([uint32]$frames[$i].Length); $w.Write([uint32]$offset)
        $offset += $frames[$i].Length
    }
    foreach ($f in $frames) { $w.Write($f) }
    $w.Flush(); $fs.Dispose()
}

New-Item -ItemType Directory -Force $OutDir | Out-Null
$ico = Join-Path $OutDir 'icon.ico'
if ((Test-Path $ico) -and -not $Force) { throw "$ico is already there; pass -Force to replace it." }
Save-Ico $ico
foreach ($pair in @(@(256, 'icon.png'), @(1024, 'icon-1024.png'))) {
    $bmp = New-Icon $pair[0]; $bmp.Save((Join-Path $OutDir $pair[1]), [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
}
Write-Host "Wrote icon.ico, icon.png, icon-1024.png to $OutDir"

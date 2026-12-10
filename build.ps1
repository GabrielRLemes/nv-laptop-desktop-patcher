# Gera o "NV Laptop-Desktop Patcher.exe".
#
#   powershell -ExecutionPolicy Bypass -File build.ps1
#
# Não precisa instalar nada: todo Windows 10/11 já tem o compilador C# do .NET Framework 4.8
# em C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe. Este script:
#   1. desenha o ícone (placa de vídeo + selo verde) e salva como .ico e .png;
#   2. compila src\App.cs, colocando dentro do .exe a tela (MainWindow.xaml), o ícone e o
#      script NvLaptopDesktopPatcher.ps1, que é quem faz o trabalho de verdade.
#
# Pra testar a interface sem pedir admin e sem mexer no Windows:
#   .\build.ps1 -AsInvoker -OutFile "$env:TEMP\teste.exe"
#   $env:NVPATCHER_TESTONLY = '1'; & "$env:TEMP\teste.exe"
param(
    [string]$OutFile,      # padrão: "NV Laptop-Desktop Patcher.exe" na pasta do projeto
    [switch]$AsInvoker     # só para testes: não pede administrador
)
$ErrorActionPreference = 'Stop'
$root  = $PSScriptRoot
$fw    = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$build = Join-Path $root 'build'
New-Item -ItemType Directory -Force -Path $build | Out-Null

# ---------- ícone (desenhado aqui mesmo, sem arquivos externos)
Add-Type -AssemblyName System.Drawing
function New-IconPng([int]$s) {
    $bmp = New-Object Drawing.Bitmap($s, $s)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'
    $k = $s / 256.0
    function RR([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
        $p = New-Object Drawing.Drawing2D.GraphicsPath
        $p.AddArc($x, $y, 2*$r, 2*$r, 180, 90); $p.AddArc($x+$w-2*$r, $y, 2*$r, 2*$r, 270, 90)
        $p.AddArc($x+$w-2*$r, $y+$h-2*$r, 2*$r, 2*$r, 0, 90); $p.AddArc($x, $y+$h-2*$r, 2*$r, 2*$r, 90, 90)
        $p.CloseFigure(); $p
    }
    # fundo
    $bg = RR (8*$k) (8*$k) (240*$k) (240*$k) (54*$k)
    $br = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.PointF(0, 0)), (New-Object Drawing.PointF($s, $s)),
            [Drawing.Color]::FromArgb(255, 30, 144, 230), [Drawing.Color]::FromArgb(255, 0, 78, 160))
    $g.FillPath($br, $bg)
    # placa de vídeo
    $white = New-Object Drawing.SolidBrush([Drawing.Color]::White)
    $card = RR (44*$k) (78*$k) (168*$k) (96*$k) (14*$k)
    $g.FillPath($white, $card)
    $g.FillRectangle($white, [float](60*$k), [float](174*$k), [float](70*$k), [float](16*$k))      # conector PCI-e
    $g.FillRectangle($white, [float](30*$k), [float](70*$k), [float](16*$k), [float](128*$k))      # suporte
    $blue = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 0, 92, 180))
    $g.FillEllipse($blue, [float](70*$k), [float](92*$k), [float](68*$k), [float](68*$k))          # ventoinha
    $g.FillEllipse($white, [float](96*$k), [float](118*$k), [float](16*$k), [float](16*$k))
    # selo de "ok"
    $g.FillEllipse((New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 34, 197, 94))), [float](150*$k), [float](150*$k), [float](92*$k), [float](92*$k))
    $pen = New-Object Drawing.Pen([Drawing.Color]::White, [float](13*$k))
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'
    $pts = [Drawing.PointF[]]@(
        [Drawing.PointF]::new([float](171*$k), [float](197*$k)),
        [Drawing.PointF]::new([float](190*$k), [float](215*$k)),
        [Drawing.PointF]::new([float](222*$k), [float](178*$k)))
    $g.DrawLines($pen, $pts)
    $g.Dispose()
    $ms = New-Object IO.MemoryStream
    $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    return ,$ms.ToArray()
}
$sizes = 16, 24, 32, 48, 64, 256
$pngs = @{}; foreach ($z in $sizes) { $pngs[$z] = New-IconPng $z }
[IO.File]::WriteAllBytes((Join-Path $build 'icon256.png'), $pngs[256])
$ico = New-Object IO.MemoryStream; $w = New-Object IO.BinaryWriter($ico)
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
foreach ($z in $sizes) {
    $w.Write([byte]($z % 256)); $w.Write([byte]($z % 256)); $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([uint16]1); $w.Write([uint16]32); $w.Write([uint32]$pngs[$z].Length); $w.Write([uint32]$offset)
    $offset += $pngs[$z].Length
}
foreach ($z in $sizes) { $w.Write($pngs[$z]) }
$w.Flush(); [IO.File]::WriteAllBytes((Join-Path $build 'icon.ico'), $ico.ToArray())

# ---------- compilação
$out = if ($OutFile) { $OutFile } else { Join-Path $root 'NV Laptop-Desktop Patcher.exe' }
$manifest = Join-Path $root 'src\app.manifest'
if ($AsInvoker) {
    $manifest = Join-Path $build 'app.asinvoker.manifest'
    (Get-Content (Join-Path $root 'src\app.manifest') -Raw).Replace('requireAdministrator', 'asInvoker') | Set-Content -LiteralPath $manifest -Encoding UTF8
}
$wpf = Join-Path $fw 'WPF'
$cscArgs = @(
    '/nologo', '/target:winexe', '/platform:x64', '/optimize+', '/codepage:65001',
    "/out:$out",
    "/win32icon:$(Join-Path $build 'icon.ico')",
    "/win32manifest:$manifest",
    "/resource:$(Join-Path $root 'NvLaptopDesktopPatcher.ps1'),backend.ps1",
    "/resource:$(Join-Path $root 'src\MainWindow.xaml'),MainWindow.xaml",
    "/resource:$(Join-Path $build 'icon256.png'),icon.png",
    "/r:$(Join-Path $wpf 'PresentationFramework.dll')",
    "/r:$(Join-Path $wpf 'PresentationCore.dll')",
    "/r:$(Join-Path $wpf 'WindowsBase.dll')",
    "/r:$(Join-Path $fw 'System.Xaml.dll')",
    "/r:$(Join-Path $fw 'System.Management.dll')",
    '/r:System.dll', '/r:System.Core.dll', '/r:System.Xml.dll',
    (Join-Path $root 'src\App.cs')
)
& (Join-Path $fw 'csc.exe') @cscArgs
if ($LASTEXITCODE -ne 0) { throw "Falha na compilação (código $LASTEXITCODE)" }
Write-Host "OK: $out" -ForegroundColor Green

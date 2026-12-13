[CmdletBinding()]
param(
    [string] $Bundle = 'build/windows/x64/runner/Release',
    [string] $Output = 'dist'
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$bundlePath = (Resolve-Path $Bundle).Path
$outputPath = [System.IO.Directory]::CreateDirectory($Output).FullName

$required = 'nearwire.exe', 'flutter_windows.dll', 'data/app.so',
    'data/flutter_assets/AssetManifest.bin'
foreach ($file in $required) {
    if (!(Test-Path -LiteralPath (Join-Path $bundlePath $file) -PathType Leaf)) {
        throw "Missing Windows runtime file: $file"
    }
}

# Flutter also needs the application-local Visual C++ runtime on clean PCs.
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or !$vs) { throw 'Visual Studio C++ build tools were not found.' }
$crt = Get-ChildItem -LiteralPath (Join-Path $vs 'VC/Redist/MSVC') -Directory |
    Where-Object Name -Match '^\d+\.\d+(\.\d+){0,2}$' |
    Sort-Object { [version] $_.Name } -Descending |
    ForEach-Object { Get-ChildItem -Path (Join-Path $_.FullName 'x64/Microsoft.VC*.CRT') -Directory -ErrorAction SilentlyContinue } |
    Select-Object -First 1
if (!$crt) { throw 'The x64 Visual C++ runtime was not found.' }
foreach ($file in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
    Copy-Item -LiteralPath (Join-Path $crt.FullName $file) -Destination $bundlePath -Force
}

$compiler = Get-Command makensis.exe -ErrorAction SilentlyContinue
$makensis = if ($compiler) {
    $compiler.Source
} else {
    Join-Path ${env:ProgramFiles(x86)} 'NSIS/makensis.exe'
}
if (!(Test-Path -LiteralPath $makensis -PathType Leaf)) { throw 'The NSIS compiler was not found.' }

$exe = Get-Item -LiteralPath (Join-Path $bundlePath 'nearwire.exe')
$info = $exe.VersionInfo
$productVersion = '{0}.{1}.{2}.{3}' -f $info.FileMajorPart, $info.FileMinorPart,
    $info.FileBuildPart, $info.FilePrivatePart
$displayVersion = '{0}.{1}.{2}' -f $info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart
$setup = Join-Path $outputPath 'Nearwire-Windows-x64-Setup.exe'
$icon = Join-Path $root 'windows/runner/resources/app_icon.ico'

& $makensis /V3 /WX "/DBUNDLE_DIR=$bundlePath" "/DSETUP_OUTPUT=$setup" "/DAPP_ICON=$icon" `
    "/DPRODUCT_VERSION=$productVersion" "/DDISPLAY_VERSION=$displayVersion" `
    (Join-Path $PSScriptRoot 'nearwire.nsi')
if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $setup -PathType Leaf)) {
    throw 'Failed to build the Windows setup program.'
}

Compress-Archive -Path "$bundlePath/*" -DestinationPath (Join-Path $outputPath 'Nearwire-Windows-x64.zip') -Force

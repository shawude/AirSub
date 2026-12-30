# Run after flutter build windows --release. Pass a clean Release directory
# containing the VC++ runtime DLLs when building for a machine without them.
param(
    [string]$ReleaseDirectory,
    [string]$Destination
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath "$PSScriptRoot\..\..").Path
if (!$ReleaseDirectory) { $ReleaseDirectory = "$repo\build\windows\x64\runner\Release" }
if (!$Destination) { $Destination = "$repo\dist\AirSub-Windows-x64.exe" }
$release = (Resolve-Path -LiteralPath $ReleaseDirectory).Path
$out = [IO.Path]::GetFullPath($Destination)
if ($out.StartsWith($release + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Place the output outside the input directory.'
}
foreach ($item in 'airsub.exe','airsub_tray.exe','airsub_tray.dll','flutter_windows.dll','data\app.so','data\icudtl.dat','data\flutter_assets\AssetManifest.bin') {
    if (!(Test-Path -LiteralPath "$release\$item" -PathType Leaf)) { throw "Missing $item" }
}
$compiler = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$bundle = Join-Path ([IO.Path]::GetDirectoryName($out)) ('AirSub-' + [Guid]::NewGuid().ToString('N') + '.zip')
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($out))
Add-Type -AssemblyName System.IO.Compression.FileSystem
try {
    [IO.Compression.ZipFile]::CreateFromDirectory($release, $bundle)
    & $compiler /nologo /target:winexe /platform:x64 /optimize+ /codepage:65001 "/out:$out" "/win32icon:$repo\windows\runner\resources\app_icon.ico" "/resource:$bundle,AirSub.zip" /reference:System.IO.Compression.dll /reference:System.IO.Compression.FileSystem.dll /reference:System.Windows.Forms.dll "$PSScriptRoot\Portable.cs"
    if ($LASTEXITCODE) { throw 'Windows package compilation failed' }
    $check = Start-Process -FilePath $out -ArgumentList '--verify' -Wait -PassThru -WindowStyle Hidden
    if ($check.ExitCode) { throw 'Windows package extraction check failed' }
    Get-Item -LiteralPath $out
} finally {
    if (Test-Path -LiteralPath $bundle -PathType Leaf) { Remove-Item -LiteralPath $bundle }
}

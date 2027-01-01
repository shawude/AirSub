# After "flutter build windows --release", run on the target architecture.
[CmdletBinding()]
param(
    [string]$ReleaseDirectory,
    [string]$Destination,
    [ValidateSet('x64', 'arm64')][string]$Architecture,
    [switch]$IncludeRuntime,
    [switch]$TestBuild
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\architecture.ps1"
$repo = (Resolve-Path -LiteralPath "$PSScriptRoot\..\..").Path
$match = [regex]::Match((Get-Content "$repo\pubspec.yaml" -Raw), '(?m)^version:\s*(\d+\.\d+\.\d+(?:-[a-zA-Z0-9.-]+)?)(?:\+(\d+))?\s*$')
if (!$match.Success) { throw 'Expected a version in pubspec.yaml.' }
$version = $match.Groups[1].Value
$assemblyVersion = ($version -split '-')[0] + '.' + [int]$match.Groups[2].Value
if (!$Architecture) {
    $Architecture = if ($ReleaseDirectory) {
        Get-AirSubBinaryArchitecture -Path (Resolve-Path -LiteralPath "$ReleaseDirectory\airsub.exe").Path
    } else {
        [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
    }
}
$Architecture = $Architecture.ToLowerInvariant()
if ($Architecture -notin 'arm64', 'x64') { throw "Unsupported Windows architecture $Architecture" }
if (!$ReleaseDirectory) { $ReleaseDirectory = "$repo\build\windows\$Architecture\runner\Release" }
if (!$Destination) {
    $folder = if ($TestBuild) { "$repo\dist\Debug" } else { "$repo\dist\Release\v$version\Windows" }
    $Destination = Join-Path $folder "AirSub-v$version-windows-$Architecture.exe"
}
$release = (Resolve-Path -LiteralPath $ReleaseDirectory).Path.TrimEnd('\')
$out = [IO.Path]::GetFullPath($Destination)
if ($out.StartsWith($release + '\', [StringComparison]::OrdinalIgnoreCase) -or
    [IO.Path]::GetExtension($out) -ne '.exe') {
    throw 'Choose an EXE destination outside the Release directory.'
}

function Find-AirSubVisualStudio {
    $where = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (!(Test-Path -LiteralPath $where)) { throw 'Visual Studio Installer is required.' }
    $toolset = if ($Architecture -eq 'arm64') { 'ARM64' } else { 'x86.x64' }
    $vs = & $where -latest -products '*' -requires "Microsoft.VisualStudio.Component.VC.Tools.$toolset" -property installationPath
    if (!$vs) { throw "Visual Studio C++ tools for $Architecture could not be found." }
    return $vs
}

function Get-AirSubRuntimeFiles([string]$VisualStudio) {
    $root = "$VisualStudio\VC\Redist\MSVC"
    $versions = Get-ChildItem -LiteralPath $root -Directory |
        Where-Object { $_.Name -match '^\d+\.\d+\.\d+(\.\d+)?$' } |
        Sort-Object { [version]$_.Name } -Descending
    foreach ($v in $versions) {
        $base = Join-Path $v.FullName $Architecture
        if (!(Test-Path -LiteralPath $base)) { continue }
        $crt = Get-ChildItem -LiteralPath $base -Directory -Filter 'Microsoft.VC*.CRT' |
            Where-Object { $_.Name -match '^Microsoft\.VC\d+\.CRT$' } |
            Sort-Object Name -Descending | Select-Object -First 1
        if ($crt -and (Test-Path -LiteralPath "$($crt.FullName)\vcruntime140.dll") -and
            (Test-Path -LiteralPath "$($crt.FullName)\msvcp140.dll")) {
            # VS may also put the x64 exception helper vcruntime140_1.dll
            # in the ARM64 CRT folder. Include only matching redistributables.
            $native = @(Get-ChildItem -LiteralPath $crt.FullName -File -Filter '*.dll' |
                Where-Object { (Get-AirSubBinaryArchitecture -Path $_.FullName) -eq $Architecture })
            if ('vcruntime140.dll' -in $native.Name -and 'msvcp140.dll' -in $native.Name) {
                return $native
            }
        }
    }
    throw "Install the Visual C++ redistributable files for $Architecture under $root."
}

# Only collect runnable files, assets and dependencies from the build tree.
$files = [ordered]@{}
foreach ($name in 'airsub.exe','airsub_tray.exe','airsub_tray.dll','flutter_windows.dll','data\app.so','data\icudtl.dat','data\flutter_assets\AssetManifest.bin') {
    if (!(Test-Path -LiteralPath "$release\$name" -PathType Leaf)) { throw "Missing $name" }
}
foreach ($file in (Get-ChildItem -LiteralPath $release -File -Recurse)) {
    $name = $file.FullName.Substring($release.Length + 1).Replace('\','/')
    if ($name -in 'airsub.exe','airsub_tray.exe','native_assets.json','data/app.so','data/icudtl.dat' -or
        $name -like 'data/flutter_assets/*' -or $name -like '*.dll') {
        $files[$name] = $file.FullName
    }
}
if ($IncludeRuntime -or $Architecture -eq 'arm64') { $vs = Find-AirSubVisualStudio }
if ($IncludeRuntime) {
    foreach ($dll in (Get-AirSubRuntimeFiles $vs)) { $files[$dll.Name] = $dll.FullName }
}
foreach ($entry in $files.GetEnumerator()) {
    if ($entry.Key -match '\.(?:exe|dll|so)$') {
        Assert-AirSubBinaryArchitecture -Path $entry.Value -Architecture $Architecture
    }
}

# The legacy .NET Framework compiler does not support /platform:arm64.
$compiler = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$defines = @()
if ($Architecture -eq 'arm64') {
    $compiler = @('Roslyn','arm64\Roslyn','amd64\Roslyn') |
        ForEach-Object { "$vs\MSBuild\Current\Bin\$_\csc.exe" } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if (!$compiler) { throw 'Install the Roslyn C# compiler in Visual Studio.' }
    $defines = @('/define:AIRSUB_ARM64')
}

$folder = [IO.Path]::GetDirectoryName($out)
[void][IO.Directory]::CreateDirectory($folder)
$temp = Join-Path $folder ('AirSub-' + [Guid]::NewGuid().ToString('N'))
# The launcher's private resource is temporary. Only the EXE is distributed.
$bundle = $temp + '.payload'
$launcher = $temp + '.exe'
$metadata = $temp + '.cs'
Add-Type -AssemblyName System.IO.Compression.FileSystem
try {
    $zip = [IO.Compression.ZipFile]::Open($bundle, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($entry in $files.GetEnumerator()) {
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $entry.Value, $entry.Key)
        }
    } finally {
        $zip.Dispose()
    }
    [IO.File]::WriteAllText($metadata, ('[assembly: System.Reflection.AssemblyVersion("' + $assemblyVersion + '")]'), [Text.Encoding]::ASCII)
    & $compiler /nologo /target:winexe "/platform:$Architecture" @defines /optimize+ /codepage:65001 "/out:$launcher" "/win32icon:$repo\windows\runner\resources\app_icon.ico" "/resource:$bundle,AirSub.zip" /reference:System.IO.Compression.dll /reference:System.IO.Compression.FileSystem.dll /reference:System.Windows.Forms.dll "$PSScriptRoot\Portable.cs" "$PSScriptRoot\RuntimeCache.cs" "$metadata"
    if ($LASTEXITCODE) { throw 'Windows package compilation failed' }
    Assert-AirSubBinaryArchitecture -Path $launcher -Architecture $Architecture
    $check = Start-Process -FilePath $launcher -ArgumentList '--verify' -Wait -PassThru -WindowStyle Hidden
    if ($check.ExitCode) { throw 'Windows package extraction check failed' }

    Copy-Item -LiteralPath $launcher -Destination $out -Force
    $digest = (Get-FileHash -LiteralPath $out -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($digest -ne (Get-FileHash -LiteralPath $launcher -Algorithm SHA256).Hash) { throw 'Launcher copy mismatch' }
    if (!$TestBuild) {
        [IO.File]::WriteAllText("$out.sha256", "$digest  $([IO.Path]::GetFileName($out))`n", [Text.Encoding]::ASCII)
    }
    Get-Item -LiteralPath $out
} finally {
    foreach ($item in $bundle,$launcher,$metadata) {
        if (Test-Path -LiteralPath $item) { Remove-Item -LiteralPath $item }
    }
}

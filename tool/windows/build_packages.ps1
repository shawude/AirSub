# Build and validate the single-file EXE using the host architecture.
# Keep intermediate files inside this checkout, even when its path is non-ASCII.
[CmdletBinding()]
param(
    [string]$Flutter,
    [switch]$Offline,
    [switch]$TestBuild,
    [switch]$CheckFileDialogs,
    [switch]$KeepBuild
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath "$PSScriptRoot\..\..").Path
if (!$Flutter) { $Flutter = (Get-Command flutter.bat -CommandType Application).Source }
$flutterBin = Split-Path -LiteralPath (Resolve-Path -LiteralPath $Flutter).Path
$flags = @(if ($Offline) { '--offline' })
python -B "$repo\tool\prepare_emoji.py" --dart "$flutterBin\dart.bat" @flags
if ($LASTEXITCODE) { throw 'Emoji resource check failed.' }
$arch = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToLowerInvariant()
if ($arch -notin 'x64', 'arm64') { throw "Unsupported Windows host: $arch" }
& "$PSScriptRoot\test_runtime.ps1"
$sdk = Split-Path -LiteralPath $flutterBin
$drives = [Collections.Generic.List[string]]::new()
$oldPath = $env:PATH
$oldSdk = $env:FLUTTER_ROOT

function Get-AirSubBuildRoot([string]$Folder) {
    if ($Folder -notmatch '[^\x00-\x7f]') { return $Folder }
    # Some Windows builds of MSBuild and impellerc cannot open Unicode paths.
    foreach ($code in 90..68) {
        $letter = [string][char]$code
        if (Get-PSDrive -Name $letter -ErrorAction SilentlyContinue) { continue }
        $drive = $letter + ':'
        & subst.exe $drive $Folder | Out-Null
        if (!$LASTEXITCODE) {
            $drives.Add($drive)
            return $drive
        }
    }
    throw "No free drive for the build directory: $Folder"
}

$stageName = 'windows-' + $arch + '-' + [Guid]::NewGuid().ToString('N')
$work = Join-Path $repo 'build'
$stage = Join-Path $work $stageName
try {
    $root = Get-AirSubBuildRoot $repo
    if ($sdk.StartsWith($repo + '\', [StringComparison]::OrdinalIgnoreCase)) {
        $sdk = $root + $sdk.Substring($repo.Length)
    } else {
        $sdk = Get-AirSubBuildRoot $sdk
    }
    $env:FLUTTER_ROOT = $sdk
    $env:PATH = "$sdk\bin;$oldPath"
    $cli = "$sdk\bin\flutter.bat"

    # Isolate CMake's absolute paths and exclude previous builds and user data.
    [void][IO.Directory]::CreateDirectory($work)
    if ((Get-Item -LiteralPath $work).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Expected a local build directory.'
    }
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    foreach ($name in 'lib','assets','shaders','windows','tool\windows') {
        & robocopy.exe "$repo\$name" "$stage\$name" /E /XJ /R:1 /W:1 /NFL /NDL /NJH /NJS /XD ephemeral build .dart_tool | Out-Null
        if ($LASTEXITCODE -gt 7) { throw "Failed to stage $name" }
    }
    foreach ($name in 'pubspec.yaml','pubspec.lock','.metadata') {
        Copy-Item -LiteralPath "$repo\$name" -Destination $stage
    }
    Push-Location -LiteralPath "$root\build\$stageName"
    try {
        & $cli pub get @flags
        if ($LASTEXITCODE) { throw 'Dependency resolution failed.' }
        & $cli build windows --release --no-pub
        if ($LASTEXITCODE) { throw 'Windows compilation failed.' }

        $build = "build\windows\$arch"
        $cache = Get-Content -LiteralPath "$build\CMakeCache.txt" | Where-Object { $_ -like 'CMAKE_COMMAND:INTERNAL=*' }
        if (!$cache) { throw 'Cannot locate the CMake used by Flutter.' }
        $cmake = $cache.Split('=', 2)[1]
        & $cmake --build $build --config Release --target airsub_network_check
        if ($LASTEXITCODE) { throw 'Network check compilation failed.' }
        & ".\$build\runner\checks\Release\airsub_network_check.exe"
        if ($LASTEXITCODE) { throw 'Network selection check failed.' }
        if ($CheckFileDialogs) {
            & $cmake --build $build --config Release --target airsub_shell_check
            if ($LASTEXITCODE) { throw 'File dialog check compilation failed.' }
            & ".\$build\runner\checks\Release\airsub_shell_check.exe"
            if ($LASTEXITCODE) { throw 'File dialog check failed.' }
        }

        $release = (Resolve-Path -LiteralPath "$build\runner\Release").Path
        & "$sdk\bin\cache\dart-sdk\bin\dart.exe" tool/windows/standby_check.dart $release
        if ($LASTEXITCODE) { throw 'Native storage and transfer checks failed.' }
        & "$PSScriptRoot\package.ps1" -Architecture $arch -ReleaseDirectory $release -IncludeRuntime -TestBuild:$TestBuild
    } finally {
        Pop-Location
    }
    if (!$KeepBuild) {
        $checked = (Resolve-Path -LiteralPath $stage).Path
        if ($checked -ne $stage -or [IO.Path]::GetDirectoryName($checked) -ne $work -or
            [IO.Path]::GetFileName($checked) -ne $stageName -or
            ((Get-Item -LiteralPath $checked).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unexpected staging path: $checked"
        }
        Remove-Item -LiteralPath $checked -Force -Recurse
    } else {
        Write-Host "Build files: $stage"
    }
} finally {
    $env:FLUTTER_ROOT = $oldSdk
    $env:PATH = $oldPath
    foreach ($drive in $drives) { & subst.exe $drive /d }
}

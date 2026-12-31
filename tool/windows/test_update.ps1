# Run in a Visual Studio x64 Developer PowerShell. The test uses only local
# synthetic launchers, without opening a window or accessing any user profile.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
if (!(Get-Command cl.exe -ErrorAction SilentlyContinue) -or $env:VSCMD_ARG_TGT_ARCH -ne 'x64') {
    throw 'Run in an x64 Visual Studio Developer PowerShell.'
}
$build = Join-Path (Resolve-Path -LiteralPath "$PSScriptRoot\..\..").Path 'build'
[void][IO.Directory]::CreateDirectory($build)
if ((Get-Item -LiteralPath $build).LinkType) { throw 'Expected a local build directory.' }
$name = 'update-test-' + [Guid]::NewGuid().ToString('N')
$fixture = Join-Path $build $name
[void](New-Item -ItemType Directory -Path $fixture)
$compiler = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$runner = "$PSScriptRoot\..\..\windows\runner"
Push-Location -LiteralPath $fixture
try {
    $flags = @('/nologo','/std:c++17','/W4','/WX','/EHsc','/DNOMINMAX','/DUNICODE','/D_UNICODE','/utf-8')
    & cl.exe @flags "$PSScriptRoot\update_check.cpp" "$runner\portable_update.cpp" /Fe:check.exe bcrypt.lib version.lib ole32.lib user32.lib
    if ($LASTEXITCODE) { throw 'Could not compile update tests.' }
    $digests = @()
    foreach ($version in 1..5) {
        $source = @"
using System.IO;
[assembly:System.Reflection.AssemblyTitle("同频")]
[assembly:System.Reflection.AssemblyProduct("AirSub")]
[assembly:System.Reflection.AssemblyVersion("$version.0.0.0")]
class Fixture {
    public static int Main(string[] args) {
        if (args.Length == 1 && args[0] == "--verify") return $version == 4 ? 1 : 0;
        File.WriteAllText("started-$version", "ok");
        return $version == 3 ? 1 : 0;
    }
}
"@
        [IO.File]::WriteAllText("$fixture\fixture.cs", $source)
        $arch = if ($version -eq 5) { 'x86' } else { 'x64' }
        & $compiler /nologo /target:winexe "/platform:$arch" /codepage:65001 "/out:$version.exe" fixture.cs
        if ($LASTEXITCODE) { throw 'Could not compile update fixture.' }
        $digests += (Get-FileHash -LiteralPath "$version.exe" -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    Copy-Item -LiteralPath '1.exe' -Destination '同频 fixture.exe'
    & '.\check.exe' @digests
    if ($LASTEXITCODE) { throw 'Portable update test failed.' }
} finally {
    Pop-Location
    $actual = (Resolve-Path -LiteralPath $fixture).Path
    if ($actual -ne $fixture -or [IO.Path]::GetDirectoryName($actual) -ne $build -or
        [IO.Path]::GetFileName($actual) -ne $name -or (Get-Item -LiteralPath $actual).LinkType -or
        (Get-ChildItem -LiteralPath $actual -Recurse -Attributes ReparsePoint -Force)) {
        throw 'Unexpected test directory.'
    }
    Remove-Item -LiteralPath $actual -Recurse -Force
}

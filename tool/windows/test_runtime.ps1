# Compile the real launcher logic with an isolated fixture entry point.
[CmdletBinding()]
param([string]$Compiler = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe")

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath "$PSScriptRoot\..\..").Path
$build = Join-Path $repo 'build'
[void][IO.Directory]::CreateDirectory($build)
if ((Get-Item -LiteralPath $build).LinkType) { throw 'Expected a local build directory.' }
$name = 'runtime-test-' + [Guid]::NewGuid().ToString('N')
$fixture = Join-Path $build $name
[void](New-Item -ItemType Directory -Path $fixture -ErrorAction Stop)
$outside = Join-Path $fixture 'outside'
$links = Join-Path $fixture 'links\AirSub\runtime'
$exe = Join-Path $fixture 'airsub.exe'
$junctions = @((Join-Path $links ('B' * 24)), (Join-Path $links ('C' * 24)))
try {
    [void][IO.Directory]::CreateDirectory($outside)
    [void][IO.Directory]::CreateDirectory($links)
    foreach ($link in $junctions) {
        [void](New-Item -ItemType Junction -Path $link -Target $outside)
    }
    & $Compiler /nologo /target:exe /platform:anycpu /optimize+ /codepage:65001 /main:RuntimeCacheCheck "/out:$exe" `
        /reference:System.IO.Compression.dll /reference:System.IO.Compression.FileSystem.dll /reference:System.Windows.Forms.dll `
        "$PSScriptRoot\Portable.cs" "$PSScriptRoot\RuntimeCache.cs" "$PSScriptRoot\RuntimeCacheCheck.cs"
    if ($LASTEXITCODE) { throw 'Launcher test compilation failed.' }
    & $exe $fixture
    if ($LASTEXITCODE) { throw 'Launcher runtime tests failed.' }
} finally {
    # Remove only our two links. Refuse recursive cleanup with any link left.
    $actual = (Resolve-Path -LiteralPath $fixture).Path
    if ($actual -ne $fixture -or [IO.Path]::GetDirectoryName($actual) -ne $build -or
        [IO.Path]::GetFileName($actual) -ne $name -or (Get-Item -LiteralPath $actual).LinkType) {
        throw 'Unexpected test directory.'
    }
    foreach ($link in $junctions) {
        if (Test-Path -LiteralPath $link) {
            $item = Get-Item -LiteralPath $link
            if ($item.LinkType -ne 'Junction' -or $item.Target -ne $outside) { throw 'Unexpected test junction.' }
            [IO.Directory]::Delete($link, $false)
        }
    }
    if (Get-ChildItem -LiteralPath $actual -Recurse -Attributes ReparsePoint -Force) {
        throw 'Unexpected link in test directory.'
    }
    Remove-Item -LiteralPath $actual -Recurse -Force
}

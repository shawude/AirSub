# Native Windows binaries use PE/COFF. Flutter's data/app.so is a Dart
# AOT snapshot in a little-endian ELF64 container, including on Windows.
function Get-AirSubBinaryArchitecture {
    param([Parameter(Mandatory)][string]$Path)

    $stream = [IO.File]::OpenRead($Path)
    try {
        $reader = [IO.BinaryReader]::new($stream)
        if ($stream.Length -lt 64) { throw "Truncated binary: $Path" }
        if ([IO.Path]::GetExtension($Path) -eq '.so') {
            if ($reader.ReadUInt32() -ne 0x464C457F -or
                $reader.ReadByte() -ne 2 -or $reader.ReadByte() -ne 1) {
                throw "Expected a little-endian ELF64 snapshot: $Path"
            }
            $stream.Position = 18
            switch ($reader.ReadUInt16()) {
                62  { return 'x64' }
                183 { return 'arm64' }
                default { throw "Unsupported snapshot machine in $Path" }
            }
        }

        if ($reader.ReadUInt16() -ne 0x5A4D) { throw "Missing DOS header: $Path" }
        $stream.Position = 60
        $offset = $reader.ReadUInt32()
        if ($offset -lt 64 -or $offset -gt $stream.Length - 26) {
            throw "Invalid PE header offset: $Path"
        }
        $stream.Position = $offset
        if ($reader.ReadUInt32() -ne 0x4550) { throw "Missing PE header: $Path" }
        $machine = $reader.ReadUInt16()
        $stream.Position = $offset + 24
        if ($reader.ReadUInt16() -ne 0x20B) { throw "Expected a PE32+ binary: $Path" }
        switch ($machine) {
            0x8664 { return 'x64' }
            0xAA64 { return 'arm64' }
            default { throw ('Unsupported PE machine 0x{0:X4} in {1}' -f $machine, $Path) }
        }
    } finally {
        $stream.Dispose()
    }
}

function Assert-AirSubBinaryArchitecture {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateSet('x64','arm64')][string]$Architecture
    )
    $actual = Get-AirSubBinaryArchitecture -Path $Path
    if ($actual -ne $Architecture) {
        throw "Architecture mismatch in $Path (expected $Architecture, got $actual)"
    }
}

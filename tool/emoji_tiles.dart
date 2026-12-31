// Pack the pinned emoji-data sheet as lossless PNG glyph records for sbix.
// Runs before pub get. The verified atlas is 63 × 63 cells of 64 px + gutters.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const _side = 64, _pitch = _side + 2, _width = _pitch * 63;
const _stride = _width * 4;

int _paeth(int a, int b, int c) {
  final pa = (b - c).abs(), pb = (a - c).abs(), pc = (a + b - 2 * c).abs();
  return pa <= pb && pa <= pc
      ? a
      : pb <= pc
      ? b
      : c;
}

Uint8List _readAtlas(Uint8List data) {
  final header = ByteData.sublistView(data);
  if (header.getUint32(16) != _width ||
      header.getUint32(20) != _width ||
      data[24] != 8 ||
      data[25] != 6 ||
      data[28] != 0) {
    throw const FormatException('Expected a non-interlaced RGBA atlas');
  }
  final chunks = BytesBuilder(copy: false);
  for (int at = 8; at < data.length;) {
    final size = header.getUint32(at);
    if (header.getUint32(at + 4) == 0x49444154) {
      chunks.add(Uint8List.sublistView(data, at + 8, at + 8 + size));
    }
    at += size + 12;
  }
  final rgba = Uint8List.fromList(zlib.decode(chunks.takeBytes()));
  if (rgba.length != (_stride + 1) * _width) {
    throw const FormatException('Unexpected atlas dimensions');
  }
  // Undo PNG scanline filters in place. Retain all four channels verbatim.
  for (var row = 0; row < _width; row++) {
    final offset = row * (_stride + 1), filter = rgba[offset];
    if (filter == 0) continue;
    for (var i = offset + 1; i <= offset + _stride; i++) {
      final left = i > offset + 4 ? rgba[i - 4] : 0;
      final up = row > 0 ? rgba[i - _stride - 1] : 0;
      final corner = row > 0 && i > offset + 4 ? rgba[i - _stride - 5] : 0;
      rgba[i] += switch (filter) {
        1 => left,
        2 => up,
        3 => (left + up) >> 1,
        4 => _paeth(left, up, corner),
        _ => throw const FormatException('Unknown PNG filter'),
      };
    }
  }
  return rgba;
}

Uint8List _u32(int n) => (ByteData(4)..setUint32(0, n)).buffer.asUint8List();

final _crcTable = List.generate(256, (v) {
  for (var i = 0; i < 8; i++) {
    v = v.isOdd ? (v >> 1) ^ 0xedb88320 : v >> 1;
  }
  return v;
});

void _chunk(BytesBuilder result, String name, List<int> data) {
  final type = ascii.encode(name);
  var crc = 0xffffffff;
  for (final part in [type, data]) {
    for (final byte in part) {
      crc = _crcTable[(crc ^ byte) & 255] ^ (crc >> 8);
    }
  }
  result
    ..add(_u32(data.length))
    ..add(type)
    ..add(data)
    ..add(_u32(crc ^ 0xffffffff));
}

Uint8List _tile(Uint8List pixels, int x, int y) {
  final result = BytesBuilder(copy: false)
    ..add(const [137, 80, 78, 71, 13, 10, 26, 10]);
  _chunk(result, 'IHDR', [..._u32(_side), ..._u32(_side), 8, 6, 0, 0, 0]);
  const width = 4 * _side;
  final rows = Uint8List(_side * (width + 1));
  final candidate = Uint8List(width);
  for (int r = 0; r < _side; r++) {
    final source =
        (y * _pitch + 1 + r) * (_stride + 1) + 1 + 4 * (x * _pitch + 1);
    final target = r * (width + 1) + 1;
    // Choose a reversible predictor per row. Use only pixels in this tile,
    // so decoding a glyph never depends on an adjacent cell in the sheet.
    var best = width * 128 + 1;
    for (var filter = 0; filter <= 4; ++filter) {
      var score = 0;
      for (var i = 0; i < width; ++i) {
        final at = source + i;
        final left = i >= 4 ? pixels[at - 4] : 0;
        final up = r > 0 ? pixels[at - _stride - 1] : 0;
        final aboveLeft = r > 0 && i >= 4 ? pixels[at - _stride - 5] : 0;
        final prediction = switch (filter) {
          1 => left,
          2 => up,
          3 => (left + up) >> 1,
          4 => _paeth(left, up, aboveLeft),
          _ => 0,
        };
        final delta = (pixels[at] - prediction) & 255;
        candidate[i] = delta;
        score += delta < 128 ? delta : 256 - delta;
        if (score >= best) break;
      }
      if (score < best) {
        best = score;
        rows[target - 1] = filter;
        rows.setRange(target, target + width, candidate);
        if (score == 0) break;
      }
    }
  }
  _chunk(result, 'IDAT', ZLibCodec(level: 9).encode(rows));
  _chunk(result, 'IEND', const []);
  return result.takeBytes();
}

Future<void> main(List<String> args) async {
  final sheet = _readAtlas(File(args[0]).readAsBytesSync());
  final coords = jsonDecode(File(args[1]).readAsStringSync()) as List;
  final file = File(args[2]).openWrite();
  try {
    for (final entry in coords) {
      final png = _tile(sheet, entry[0] as int, entry[1] as int);
      file
        ..add(_u32(png.length))
        ..add(png);
    }
  } finally {
    await file.close();
  }
}

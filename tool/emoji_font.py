"""Build a private, offline bitmap fallback from the same pinned pairing artwork.

No Apple system font is read. The copyright of the artwork remains with Apple.
The generated font and all third-party build inputs stay out of source control.
"""

import json
import os
from pathlib import Path
import shutil
from struct import unpack
import subprocess
import sys
from tempfile import TemporaryDirectory
from urllib.request import urlopen
from hashlib import sha256

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / "build/emoji"
FONT = ROOT / "assets/airsub-emoji.ttf"
FAMILY = "AirSub Emoji"
WHEEL = "fonttools-4.59.1-py3-none-any.whl"
WHEEL_URL = "https://files.pythonhosted.org/packages/0f/64/9d606e66d498917cd7a2ff24f558010d42d6fd4576d9dd57f0bd98333f5a/" + WHEEL
INPUTS = {
    "emoji.json": "8736d721991e48c41c57acc46b65e5d32258a45e4bcdebcc6012f420f81e775d",
    "sheet_apple_64.png": "41d18ec0793a7cfde47c06b994e9848de39ad50bf0abb453cb2fe9d845eea543",
    WHEEL: "647db657073672a8330608970a984d51573557f328030566521bc03415535042",
}


def fetch(name, revision, offline):
    path = CACHE / name
    if path.is_file() and sha256(path.read_bytes()).hexdigest() == INPUTS[name]:
        return
    if offline:
        raise RuntimeError(f"Missing build input {name}. Run tool/prepare_emoji.py online once.")
    url = WHEEL_URL if name == WHEEL else f"https://raw.githubusercontent.com/iamcal/emoji-data/{revision}/{name}"
    for attempt in range(3):
        try:
            with urlopen(url, timeout=90) as response:
                data = response.read(25 * 1024 * 1024)
            if sha256(data).hexdigest() != INPUTS[name]:
                raise ValueError(f"Unexpected digest for {name}")
            if path.is_symlink():
                raise RuntimeError(f"Unexpected symlink at {path}")
            path.write_bytes(data)
            return
        except (OSError, ValueError):
            if attempt == 2:
                raise


def sequences():
    rows = json.loads((CACHE / "emoji.json").read_text(encoding="utf8"))
    result, variations = {}, set()
    for base in rows:
        for item in [base, *base.get("skin_variations", {}).values()]:
            if not item.get("has_img_apple"):
                continue
            codes = tuple(int(c, 16) for c in item["unified"].split("-"))
            # Register variation sequences with cmap format 14. The shaper
            # then consumes VS16 before resolving longer ZWJ combinations.
            for i, code in enumerate(codes):
                if code == 0xFE0F and i:
                    variations.add((codes[i-1], code, None))
            key = tuple(c for c in codes if c != 0xFE0F)
            result[key] = (item["sheet_x"], item["sheet_y"])
    if len(result) != 3946:
        raise ValueError("Unexpected Apple emoji sequence count")
    return result, sorted(variations)


def compile_font(records, variations, pngs, target):
    # A hash-pinned pure-Python wheel is loaded only for this process. No
    # changes to a developer's global Python packages are required.
    sys.path.insert(0, str(CACHE / WHEEL))
    from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
    from fontTools.fontBuilder import FontBuilder
    from fontTools.ttLib import newTable
    from fontTools.ttLib.tables._g_l_y_f import Glyph as Outline
    from fontTools.ttLib.tables.sbixGlyph import Glyph
    from fontTools.ttLib.tables.sbixStrike import Strike

    keys = sorted(records)
    characters = sorted({code for key in keys for code in key})
    cmap = {code: f"u{code:X}" for code in characters}
    names = {key: cmap[key[0]] if len(key) == 1 else f"lig{i}" for i, key in enumerate(keys)}
    order = [".notdef", *cmap.values(), *(names[k] for k in keys if len(k) > 1)]
    font = FontBuilder(1024, isTTF=True)
    font.setupGlyphOrder(order)
    font.setupCharacterMap(cmap, uvs=variations)
    font.setupGlyf({n: Outline() for n in order})
    visible = set(names.values())
    font.setupHorizontalMetrics({n: (1024 if n in visible else 0, 0) for n in order})
    font.setupHorizontalHeader(ascent=800, descent=-224)
    font.setupNameTable({
        "familyName": FAMILY, "styleName": "Regular",
        "psName": "AirSubEmoji-Regular", "fullName": FAMILY,
        "copyright": "Emoji artwork copyright Apple Inc. All rights reserved.",
    })
    font.setupOS2(sTypoAscender=800, sTypoDescender=-224, usWinAscent=800, usWinDescent=224)
    font.setupPost()
    font.setupMaxp()
    # Match the longest supported sequence first, e.g. profession + skin tone.
    rules = [
        f"sub {' '.join(cmap[c] for c in key)} by {names[key]};"
        for key in sorted(keys, key=lambda k: -len(k)) if len(key) > 1
    ]
    addOpenTypeFeaturesFromString(font.font, "languagesystem DFLT dflt; languagesystem latn dflt;"
                                 "feature ccmp {" + "\n".join(rules) + "} ccmp;")
    table, strike = newTable("sbix"), Strike(ppem=64)
    with pngs.open("rb") as stream:
        for key in keys:
            length, = unpack(">I", stream.read(4))
            data = stream.read(length)
            if len(data) != length or not data.startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError("Invalid bitmap glyph")
            name = names[key]
            strike.glyphs[name] = Glyph(glyphName=name, originOffsetX=0, originOffsetY=-14,
                                        graphicType="png ", imageData=data)
        if stream.read(1):
            raise ValueError("Unexpected trailing emoji data")
    table.strikes[64] = strike
    font.font["sbix"] = table
    font.font["head"].created = font.font["head"].modified = 3800000000
    font.font.recalcTimestamp = font.font.recalcBBoxes = False
    font.save(str(target))


def prepare_font(revision, offline, dart=None):
    CACHE.mkdir(parents=True, exist_ok=True)
    tiles = ROOT / "tool/emoji_tiles.dart"
    stamp = CACHE / "built.txt"
    identity = sha256(revision.encode() + Path(__file__).read_bytes() + tiles.read_bytes()).hexdigest()
    if FONT.is_symlink():
        raise RuntimeError(f"Unexpected symlink at {FONT}")
    if FONT.is_file() and stamp.is_file():
        if stamp.read_text("ascii").split() == [identity, sha256(FONT.read_bytes()).hexdigest()]:
            return
    for name in INPUTS:
        fetch(name, revision, offline)
    dart = dart or shutil.which("dart")
    if not dart:
        raise RuntimeError("Dart SDK not found. Put the Flutter bin directory on PATH.")
    records, variants = sequences()
    with TemporaryDirectory(dir=CACHE) as scratch:
        folder = Path(scratch)
        coords, glyphs, output = folder / "sheet.json", folder / "glyphs.bin", folder / "font.ttf"
        coords.write_text(json.dumps([records[k] for k in sorted(records)]), encoding="ascii")
        subprocess.run([dart, str(tiles), str(CACHE / "sheet_apple_64.png"), str(coords), str(glyphs)],
                       check=True, cwd=ROOT)
        compile_font(records, variants, glyphs, output)
        os.replace(output, FONT)
        stamp.write_text(f"{identity} {sha256(FONT.read_bytes()).hexdigest()}\n", encoding="ascii")

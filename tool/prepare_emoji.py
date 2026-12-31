"""Prepare the shared color emoji fallback and ten high-resolution pairing symbols.

Artwork © Apple Inc. See https://github.com/iamcal/emoji-data#image-sets
for usage restrictions. Do not commit these assets to the public repository.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from pathlib import Path
from time import sleep
from urllib.request import urlopen

from emoji_font import prepare_font

ASSETS = Path(__file__).resolve().parents[1] / "assets"
REVISION = "e77759c296ed37beb0dbd63908b43d8619509c6d"
BASE = f"https://raw.githubusercontent.com/iamcal/emoji-data/{REVISION}/img-apple-160"
DIGESTS = {
    "1f319": "ad767c9ecd4b9af326e2faa36fe737bd6fa8cb10d5aa89b674484f934aae745f",
    "1f34e": "ec18682529e9f6e330cc9c491aadc21d64ff45618758229d95b92b7a448ccc3b",
    "1f43c": "018aeee1b29e216761b806caac76a55f00acdde2c9a5a3c22abb00e39e023387",
    "1f697": "1671551caa2dc9a43b02ac5bd51fe68f1c4ba6109ffa4245502d2e1902cb04e2",
    "1f3b8": "37a691e31b0dc30e2bfeee110ce523db1ab53eb6118496dbf20dae6b6b160c77",
    "1f680": "5b8e5efee9d84d985190844f7d726966a83cba09a6a4b02b2af06712924e280d",
    "1f34c": "5350c572ace3a51472a3e74bcb7c151af0bef5f69365939147243264d6c78c21",
    "1f422": "5eee7eaaeefe0c3b3b01e7813eb6c4078efa171b2960bebed2cb1800ef952623",
    "1f388": "16559e46596508538a247a1d854a24ecc0392d2d9bff98816ad14596bbe5ca0b",
    "1f349": "8bbf2bc988dd0f8fc5cbd9dfd1d5b2632e086c87478371c919b4d54a5dad0b6e",
}


def prepare(code, offline):
    target = ASSETS / f"pairing-{code}.png"
    if target.is_file() and sha256(target.read_bytes()).hexdigest() == DIGESTS[code]:
        return
    if offline:
        raise RuntimeError(f"Missing or invalid {target.name}. Run python tool/prepare_emoji.py")
    for attempt in range(3):
        try:
            with urlopen(f"{BASE}/{code}.png", timeout=20) as response:
                data = response.read(128 * 1024)
            break
        except OSError:
            if attempt == 2:
                raise
            sleep(attempt + 1)
    if sha256(data).hexdigest() != DIGESTS[code]:
        raise RuntimeError(f"Unexpected artwork for {code}")
    if target.is_symlink():
        raise RuntimeError(f"Unexpected symlink at {target.name}")
    target.write_bytes(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--offline", action="store_true", help="only verify local artwork")
    parser.add_argument("--dart", help="Dart executable, defaults to the SDK on PATH")
    args = parser.parse_args()
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(lambda code: prepare(code, args.offline), DIGESTS))
    print(f"Verified {len(DIGESTS)} pairing symbols.")
    prepare_font(REVISION, args.offline, args.dart)
    print("Verified AirSub Emoji.")


if __name__ == "__main__":
    main()

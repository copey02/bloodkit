"""Regenerate the source measurements with SLIDE Wave 34 and ImageMagick."""
from collections import Counter
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ART = [HERE.parent / path for path in (
    "glass-media-transport/art/BlueHour.jpg", "glass-color-picker/art/Pond.jpg",
    "glass-table/art/Trails.jpg", "sidebar-inspector/art/Tide.jpg")]


def measure(source, folder, slide):
    png, archive = folder / (source.stem + ".png"), folder / (source.stem + ".slide")
    subprocess.run(["magick", source, "-strip", "-depth", "8", "PNG24:" + str(png)], check=True)
    subprocess.run([slide, "pack", png, archive, "--preset", "wave34", "--jobs", "4", "--verify"], check=True)
    data = archive.read_bytes()
    assert data[:4] == b"SLD2" and data[12:15] == bytes([8, 3, 0])
    w, h = struct.unpack_from("<II", data, 4)
    directory, count = struct.unpack_from("<II", data, 20)
    offsets = (struct.unpack_from("<I", data, directory + i * 12)[0] for i in range(count))
    assert count and all(data[offset] == 17 for offset in offsets)
    rgb = subprocess.check_output(["magick", png, "-depth", "8", "rgb:-"])
    assert len(rgb) == w * h * 3
    bins = []
    for channel in range(3):
        hist = Counter(rgb[channel::3])
        bins.append([sum(hist[i] for i in range(n, n + 4)) for n in range(0, 256, 4)])
    return dict(name=source.stem, width=w, height=h, archived=len(data), bins=bins)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        facts = [measure(file, Path(work), sys.argv[1]) for file in ART]
        (HERE / "measurements.json").write_text(json.dumps(facts, indent=2) + "\n")

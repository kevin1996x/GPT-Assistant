"""Chart fills are visible against both opaque pet/card theme stops."""
from pathlib import Path
import re

source = Path("Sources/BubbleStyle.swift").read_text()
def palette(name):
    line = next(line for line in source.splitlines() if f"var {name}:NSColor" in line)
    return [bytes.fromhex(color) for color in re.findall(r"0x([A-Fa-f0-9]{6})", line)]
def luminance(rgb):
    def linear(c):
        s = c / 255
        return s / 12.92 if s <= 0.04045 else ((s + 0.055) / 1.055) ** 2.4
    return sum(c * weight for c, weight in zip(map(linear, rgb), (0.2126, 0.7152, 0.0722)))
def ratio(a, b):
    lower, upper = sorted([luminance(a), luminance(b)])
    return (upper + 0.05) / (lower + 0.05)
high, low, fills = (palette(name) for name in ("high", "low", "chartFill"))
assert len(high) == len(low) == len(fills) == 5
ratios = [ratio(background, fill) for a, b, fill in zip(high, low, fills) for background in (a, b)]
assert min(ratios) >= 3, ratios
print(f"PASS chart fill contrast for {len(ratios)} theme pairs; minimum {min(ratios):.3f}")

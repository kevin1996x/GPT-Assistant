"""Verify small foreground text on all opaque panel backgrounds, including both gradient stops."""
from pathlib import Path
import sys
import re


def luminance(rgb):
    def linear(component):
        c = component / 255
        return c / 12.92 if c <= .04045 else ((c + .055) / 1.055) ** 2.4
    return sum(weight * linear(component) for weight, component in zip((.2126, .7152, .0722), rgb))


def ratio(a, b):
    x, y = sorted((luminance(a), luminance(b)))
    return (y + .05) / (x + .05)


mac = Path('Sources/BubbleStyle.swift').read_text().split('func tint(')[0]
colors = [[bytes.fromhex(h) for h in re.findall(r'0x([A-Fa-f0-9]{6})', line)]
          for line in mac.splitlines() if re.search(r'var (high|low|ink|sub):NSColor|case .*:return shade', line)]
assert len(colors) == 7 and all(len(row) == 5 for row in colors)
swift = [ratio(bg, fg) for palette in zip(*colors) for bg in palette[:2] for fg in palette[2:]]
if "--mac-only" in sys.argv:
    print(f"Small text contrast, minimum of {len(swift)} Mac pairs {min(swift):.3f}")
    assert min(swift)>=4.5
    sys.exit(0)
win = Path('Windows/GptAssistant.Windows/QuotaCard.cs').read_text().split('public PanelColors(bool dark,bool pink)')[1]
rows = [re.findall(r'C\((\d+), (\d+), (\d+)\)', line) for line in win.splitlines()
        if re.match(r'\s+(Background|Foreground|Muted|Accent|Red|Yellow|Green) = ', line)]
assert [len(row) for row in rows] == [4, 2, 2, 4, 2, 2, 2]
wpf = []
for i in range(4):
    palette = [tuple(map(int, row[i if len(row) == 4 else i // 2])) for row in rows]
    wpf.extend(ratio(palette[0], fg) for fg in palette[1:])
print(f"Small text contrast, minimum of {len(swift)} Mac pairs {min(swift):.3f}, {len(wpf)} Windows pairs {min(wpf):.3f}")
assert min(swift + wpf) >= 4.5

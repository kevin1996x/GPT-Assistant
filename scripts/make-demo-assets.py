#!/usr/bin/env python3
"""Create original, geometric test fixtures. No reference art or network use."""
import json
import struct
import sys
import zlib
from pathlib import Path

def chunk(name, data):
    return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))

def png(path, width, height, rects):
    rows = [bytearray(width * 4) for _ in range(height)]
    for x0, y0, x1, y1, rgba in rects:
        fill = bytes(rgba) * (x1 - x0)
        for y in range(y0, y1):
            rows[y][x0*4:x1*4] = fill
    data = b"".join(b"\0"+row for row in rows)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" +
        chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)) +
        chunk(b"IDAT", zlib.compress(data, 6)) + chunk(b"IEND", b""))

def delays(total, count):
    base, extra = divmod(total, count)
    return [base+(i<extra) for i in range(count)]

def main():
    root = Path(sys.argv[1])
    root.mkdir(parents=True, exist_ok=True)
    names = ["idle","running-right","running-left","waving","jumping",
             "failed","waiting","working","review","look"]
    totals = [1200,960,960,1370,1180,1930,2200,1040,1890,1600]
    for profile, color in [
        ("remielle",(211,112,158,255)), ("a",(114,142,213,255)),
        ("b2",(143,109,194,255)), ("seat",(46,155,145,255))]:
        dest = root / profile
        dest.mkdir(exist_ok=True)
        # Central rectangle with distinct accents is a test geometry, not a character.
        png(dest/"mask.png",192,208,[(45,29,147,178,color),(74,64,118,88,(255,255,255,255))])
        rects=[]
        for slot in range(88):
            row,col=divmod(slot,8)
            x,y=col*384,row*416
            top=244 if row==5 else 56
            bottom=366 if row==5 else 358
            rects += [(x+98,y+top,x+286,y+bottom,color),
                      (x+145+col*4,y+top+16,x+171+col*4,y+top+42,(255,255,255,255))]
        png(dest/"atlas.png",3072,4576,rects)
        timing={"states":[{"code":name,"delay":delays(total,16 if name=="look" else 8)} for name,total in zip(names,totals)]}
        if profile != "remielle":
            wave=[]
            for slot in range(24):
                row,col=divmod(slot,8)
                x,y=col*384,row*416
                wave += [(x+98,y+56,x+286,y+358,color),
                         (x+120+slot%8*9,y+85,x+146+slot%8*9,y+111,(255,255,255,255))]
            png(dest/"wave.png",3072,1248,wave)
            timing["states"][3]["smooth"]=delays(1370,24)
        (dest/"timing.json").write_text(json.dumps(timing,indent=2)+"\n")
    # Independently generated four-point accent icon (not the original game icon).
    rects=[]
    for y in range(8,56):
        half=max(2,24-abs(y-32))
        rects.append((32-half,y,32+half+1,y+1,(213,108,170,255)))
    png(root/"lumen.png",64,64,rects)

if __name__=="__main__":
    if len(sys.argv)!=2: raise SystemExit("usage: make-demo-assets.py OUTPUT_DIR")
    main()

from pathlib import Path
import re
def extract(name):
    log=(Path("out")/(name+".txt")).read_text(encoding="utf-8-sig")
    return [re.sub(r"^\S+ ", "", line.split(" coverage=")[0]) for line in log.splitlines() if " advance=" in line],log.count("native-miss")
base,_=extract("baseline")
assert len(base)==75,base
for variant in ("native-raw","native-rgb"):
    actual,miss=extract(variant)
    print(f"{variant}: native fallback glyphs={miss}, identical layout rows={sum(x==y for x,y in zip(base,actual))}/{len(base)}")
    assert base==actual, f"{variant} changed layout positions"
import struct
def loadbmp(path):
    b=path.read_bytes()
    off=struct.unpack_from("<I",b,10)[0]
    w,h=struct.unpack_from("<ii",b,18)
    stride=(3*w+3)&~3
    return w,h,[b[off+i*stride:off+i*stride+w*3] for i in range(h)][::-1]
for dpi in ("1","1.25","1.5"):
    out=Path("out")
    raw=out/f"native-raw-{dpi}.bmp"
    w,h,source=loadbmp(raw)
    _,_,fallback=loadbmp(out/f"native-rgb-gray-fallback-{dpi}.bmp")
    _,_,rgb=loadbmp(out/f"native-rgb-{dpi}.bmp")
    assert source==fallback,f"Gray fallback changed at {dpi}"
    count=sum(1 for row in rgb for i in range(0,len(row),3) if row[i:i+1]!=row[i+1:i+2] or row[i+1:i+2]!=row[i+2:i+3])
    print(f"{dpi}: identical full gray fallback, {count} RGB edge pixels")
    assert count>0

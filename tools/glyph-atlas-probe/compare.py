from pathlib import Path
import re
def extract(name):
    log=(Path("out")/(name+".txt")).read_text(encoding="utf-8-sig")
    return [re.sub(r"^\S+ ", "", line.split(" coverage=")[0]) for line in log.splitlines() if " advance=" in line],log.count("native-miss")
base,_=extract("baseline")
assert len(base)==75,base
for variant in ("native-raw","native-gamma","native-natural","native-gdi-natural","native-gdi-classic"):
    actual,miss=extract(variant)
    print(f"{variant}: native fallback glyphs={miss}, identical layout rows={sum(x==y for x,y in zip(base,actual))}/{len(base)}")
    assert base==actual, f"{variant} changed layout positions"

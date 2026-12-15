#!/usr/bin/env python3
import sys
def parse(path):
    d = open(path, "rb").read()
    hdr = 3 if d[0] == 0xFF else 2
    p = hdr
    n = int.from_bytes(d[p:p+3], "big"); p += 3 + n
    recs = {}
    while p < len(d):
        e = d.index(0, p); label = d[p:e].decode(); p = e + 1
        n = int.from_bytes(d[p:p+3], "big"); p += 3
        recs[label] = d[p:p+n]; p += n
    return d[:hdr], recs
def num(b): return int.from_bytes(b[-4:], "big")
if __name__ == "__main__":
    h, r = parse(sys.argv[1])
    print(h.hex(), {k: (num(v) if len(v) <= 4 else "%dB" % len(v)) for k, v in r.items() if k in sys.argv[2:] or len(sys.argv) == 2})

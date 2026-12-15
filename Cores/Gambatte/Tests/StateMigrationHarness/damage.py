#!/usr/bin/env python3
# damage.py IN OUT KEEP...|-DROP|+COUNT|NAME=VALUE...|NAME/SIZE...
# Rewrites an old-engine state keeping only the named records, dropping one
# with -NAME, keeping all and adding COUNT tiny extra records with +COUNT, or
# keeping all and setting number records with NAME=VALUE (same width) or cutting
# a record to SIZE bytes with NAME/SIZE.
# Used to check that the converter rejects damaged states, and to set up clocks.
import sys
from state import parse
head, recs = parse(sys.argv[1])
args = sys.argv[3:]
extra = 0
if args and all("=" in a or "/" in a for a in args):
    keep = list(recs)
    for a in args:
        if "=" in a:
            k, v = a.split("=")
            recs[k] = int(v).to_bytes(len(recs[k]), "big")
        else:
            k, n = a.split("/")
            recs[k] = recs[k][:int(n)]
elif len(args) == 1 and args[0].startswith("+"):
    keep, extra = list(recs), int(args[0][1:])
elif len(args) == 1 and args[0].startswith("-"):
    keep = [k for k in recs if k != args[0][1:]]
else:
    keep = args
out = bytearray(head) + bytes(3)  # no thumbnail
for k in keep:
    out += k.encode() + b"\0" + len(recs[k]).to_bytes(3, "big") + recs[k]
for i in range(extra):
    out += b"x%d\0" % i + (1).to_bytes(3, "big") + b"\0"
open(sys.argv[2], "wb").write(out)

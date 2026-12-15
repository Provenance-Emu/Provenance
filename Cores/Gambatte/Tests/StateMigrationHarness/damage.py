#!/usr/bin/env python3
# damage.py IN OUT KEEP...|-DROP
# Rewrites an old-engine state keeping only the named records, or dropping one
# with -NAME. Used to check that the converter rejects incomplete states.
import sys
from state import parse
head, recs = parse(sys.argv[1])
args = sys.argv[3:]
if len(args) == 1 and args[0].startswith("-"):
    keep = [k for k in recs if k != args[0][1:]]
else:
    keep = args
out = bytearray(head) + bytes(3)  # no thumbnail
for k in keep:
    out += k.encode() + b"\0" + len(recs[k]).to_bytes(3, "big") + recs[k]
open(sys.argv[2], "wb").write(out)

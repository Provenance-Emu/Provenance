#!/bin/bash
# ARM64 core 3.0.4-6-g6982e723 looks up its shaders and game database in pcsx2/resources.
set -euo pipefail
revision=6982e723fe03c67f5101561c87029e216cc48db7
digest=a0bf20c65d4f4b02ef720f7418858a7a1ca9bb36d26a5fcc4ad0fa17376bca45
cache="$1"
dest="$2/ARMSX2Resources"
archive="$cache/armsx2-$revision.tar.gz"
mkdir -p "$cache" "$dest"
if ! echo "$digest  $archive" | shasum -a 256 -c - >/dev/null 2>&1; then
    tmp=$(mktemp "$cache/armsx2.XXXXXX")
    curl -fsSL --retry 3 --max-time 600 "https://codeload.github.com/ARMSX2/ARMSX2/tar.gz/$revision" -o "$tmp"
    echo "$digest  $tmp" | shasum -a 256 -c -
    mv "$tmp" "$archive"
fi
prefix="ARMSX2-$revision"
tar xf "$archive" -C "$dest" --strip-components=3 "$prefix/bin/resources"
tar -xOf "$archive" "$prefix/COPYING.GPLv3" > "$dest/COPYING.GPLv3"
test -s "$dest/GameIndex.yaml" && test -d "$dest/shaders" && test -d "$dest/fonts"

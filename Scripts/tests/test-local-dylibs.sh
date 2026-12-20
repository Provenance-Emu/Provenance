#!/usr/bin/env bash
# Exercise the real downloader without network access or the developer's modules.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir scripts bin
cp "$root/CoresRetro/RetroArch/scripts/local-dylibs.sh" scripts/
printf '%s\n' '- name: sample' '  local: true' > scripts/cores.yml
export PATH="$tmp/bin:$PATH"
cat > bin/curl <<'EOF'
#!/usr/bin/env bash
# Simulate a successful command that never created the ZIP.
exit 0
EOF
cat > bin/gh <<'EOF'
#!/usr/bin/env bash
set -eu
while (( $# )); do
    case "$1" in
        --pattern) asset="$2"; shift ;;
        --dir) dir="$2"; shift ;;
    esac
    shift
done
cd "$dir"
name="${asset%.zip}"
if [[ "${BAD:-}" && "$name" == *_ios.dylib ]]; then
    name=wrong.dylib
fi
echo good > "$name"
zip -q "$asset" "$name"
rm "$name"
EOF
chmod +x bin/*
if BAD=1 bash scripts/local-dylibs.sh fetch; then
    echo "Expected failure for a ZIP missing the iOS dylib" >&2
    exit 1
fi
test ! -e modules/wrong.dylib
test ! -e modules/sample_libretro_ios.dylib
grep -qx good modules/sample_libretro_tvos.dylib
bash scripts/local-dylibs.sh fetch
grep -qx good modules/sample_libretro_ios.dylib

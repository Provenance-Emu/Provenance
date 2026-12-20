#!/usr/bin/env bash
# local-dylibs.sh — publish/fetch the custom-built libretro dylibs.
#
# Some cores are NOT on the libretro buildbot: they are custom Provenance builds
# (flycast-jitless). cores.yml marks them `local: true`, which stops
# get-modules.sh downloading or pruning them — but says nothing about where they
# live. They are gitignored (modules/.gitignore is `*`), so until now they existed
# only on the machine that built them and were one `rm -rf modules/` from gone.
#
# They are stored as release assets on provenance-dylibs rather than committed,
# because a 13 MB binary per rebuild is not something to put in git history. The
# store is public, so anyone building from source can fetch the binaries; some
# cores' sources (flycast-jitless) are still private.
#
# Usage:
#   ./local-dylibs.sh upload [core...]   # after building locally — push to the store
#   ./local-dylibs.sh fetch  [core...]   # on a fresh clone / CI — pull into modules/
#   ./local-dylibs.sh list               # what cores.yml marks local, and what is on disk
#
# With no core names, acts on every `local: true` core in cores.yml.
#
# Auth: `fetch` downloads the public release assets with curl and needs no token.
# If that fails (for example a private DYLIBS_REPO), it falls back to `gh`, which
# uses GH_TOKEN or your gh login. `upload` always needs `gh` with write access.
#
# Config (env overrides):
#   DYLIBS_REPO  default Provenance-Emu/provenance-dylibs
#   DYLIBS_TAG   default latest

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULES_DIR="$(cd "$SCRIPT_DIR/.." && pwd)/modules"
CORES_YML="$SCRIPT_DIR/cores.yml"

DYLIBS_REPO="${DYLIBS_REPO:-Provenance-Emu/provenance-dylibs}"
DYLIBS_TAG="${DYLIBS_TAG:-latest}"

die() { echo "error: $*" >&2; exit 1; }
info() { echo "  $*"; }

need_gh() { command -v gh >/dev/null 2>&1 || die "gh CLI is required for this command"; }
[ -f "$CORES_YML" ] || die "cores.yml not found at $CORES_YML"
mkdir -p "$MODULES_DIR"

# Defaults for ios/tvos are "true", matching CoreEntry.__init__ in
# Scripts/generators/generate_core_lists.py (default=True) — a core omitting the flags is
# built for both platforms. Safe only because the explicit `ios: false` /
# `tvos: false` rules below set them back; an earlier attempt at this default
# WITHOUT those rules made every core tvos=true and broke the build.
#
# Parse cores.yml for `local: true` entries, emitting
#   "<name>|<filename>|<ios_filename>|<tvos_filename>|<ios>|<tvos>"
# Separator is "|", NOT tab: tab is IFS *whitespace*, so bash collapses runs of it
# into one delimiter and silently drops empty fields — which shifts every value left
# when a core omits `filename`.
# Deliberately not using a YAML library: this script has to run on a bare CI runner
# and on a fresh clone, where PyYAML may not be installed.
local_cores() {
    awk '
        function flush() { if (name != "" && islocal) print name "|" fname "|" iosf "|" tvosf "|" ios "|" tvos }
        /^[[:space:]]*-[[:space:]]*name:[[:space:]]*/ {
            flush()
            name = $0
            sub(/^[[:space:]]*-[[:space:]]*name:[[:space:]]*/, "", name)
            gsub(/["\047]/, "", name)
            islocal = 0; fname = ""; iosf = ""; tvosf = ""; ios = "true"; tvos = "true"
            next
        }
        /^[[:space:]]*local:[[:space:]]*true/  { islocal = 1 }
        /^[[:space:]]*ios:[[:space:]]*true/     { ios = "true" }
        /^[[:space:]]*ios:[[:space:]]*false/    { ios = "false" }
        /^[[:space:]]*tvos:[[:space:]]*true/    { tvos = "true" }
        /^[[:space:]]*tvos:[[:space:]]*false/   { tvos = "false" }
        /^[[:space:]]*filename:[[:space:]]*/ {
            fname = $0; sub(/^[[:space:]]*filename:[[:space:]]*/, "", fname); gsub(/["\047]/, "", fname)
        }
        /^[[:space:]]*ios_filename:[[:space:]]*/ {
            iosf = $0; sub(/^[[:space:]]*ios_filename:[[:space:]]*/, "", iosf); gsub(/["\047]/, "", iosf)
        }
        /^[[:space:]]*tvos_filename:[[:space:]]*/ {
            tvosf = $0; sub(/^[[:space:]]*tvos_filename:[[:space:]]*/, "", tvosf); gsub(/["\047]/, "", tvosf)
        }
        END { flush() }
    ' "$CORES_YML"
}

# Mirrors CoreEntry.ios_filename()/tvos_filename() in Scripts/generators/generate_core_lists.py:
# per-platform override wins, then the neutral `filename`, then the default
# <name>_libretro_<platform>.dylib. Keep in step with that file — a mismatch here
# means uploading under a name the build never looks for.
#
# Also respects the ios/tvos flags, so a core disabled on a platform is not reported
# missing (and does not fail `fetch`) for a dylib nothing will ever consume.
dylibs_for() {
    local name="$1" fname="$2" iosf="$3" tvosf="$4" ios="$5" tvos="$6"
    local ios_name tvos_name
    ios_name="${iosf:-${fname:-${name}_libretro_ios.dylib}}"
    tvos_name="${tvosf:-${fname:-${name}_libretro_tvos.dylib}}"
    [ "$ios" = "true" ] && echo "$ios_name"
    # A neutral filename means iOS and tvOS share a NAME, not a file — the buildbot
    # ships genuinely different per-platform binaries under it. So only emit the tvOS
    # entry when it differs, otherwise a single-file core is listed twice.
    if [ "$tvos" = "true" ] && [ "$tvos_name" != "$ios_name" ]; then
        echo "$tvos_name"
    elif [ "$tvos" = "true" ] && [ "$ios" != "true" ]; then
        echo "$tvos_name"
    fi
}

selected_cores() {
    if [ "$#" -gt 0 ]; then
        for want in "$@"; do
            local row; row=$(local_cores | awk -F'|' -v w="$want" '$1==w')
            [ -n "$row" ] || die "'$want' is not a local: true core in cores.yml"
            echo "$row"
        done
    else
        local_cores
    fi
}

ensure_release() {
    gh release view "$DYLIBS_TAG" --repo "$DYLIBS_REPO" >/dev/null 2>&1 && return 0
    info "creating release '$DYLIBS_TAG' on $DYLIBS_REPO"
    gh release create "$DYLIBS_TAG" --repo "$DYLIBS_REPO" \
        --title "Custom libretro dylibs" \
        --notes "Custom Provenance builds of libretro cores that are not on the buildbot. Rolling — assets are replaced in place by local-dylibs.sh upload." \
        >/dev/null
}

cmd_list() {
    echo "local: true cores in cores.yml  (store: $DYLIBS_REPO @ $DYLIBS_TAG)"
    while IFS='|' read -r name fname iosf tvosf ios tvos; do
        [ -n "$name" ] || continue
        while read -r d; do
            [ -n "$d" ] || continue
            if [ -f "$MODULES_DIR/$d" ]; then
                printf "  %-40s present  %s\n" "$d" "$(du -h "$MODULES_DIR/$d" | cut -f1)"
            else
                printf "  %-40s MISSING\n" "$d"
            fi
        done < <(dylibs_for "$name" "$fname" "$iosf" "$tvosf" "$ios" "$tvos")
    done < <(local_cores)
}

cmd_upload() {
    need_gh
    ensure_release
    local n=0
    while IFS='|' read -r name fname iosf tvosf ios tvos; do
        [ -n "$name" ] || continue
        while read -r d; do
            [ -n "$d" ] || continue
            local src="$MODULES_DIR/$d"
            if [ ! -f "$src" ]; then
                info "skip $d (not present locally)"
                continue
            fi
            local tmp; tmp=$(mktemp -d)
            # Zip from inside modules/ so the archive contains a bare dylib, matching
            # the buildbot layout that get-modules.sh already knows how to unzip.
            ( cd "$MODULES_DIR" && zip -q -j "$tmp/$d.zip" "$d" )
            info "uploading $d.zip ($(du -h "$tmp/$d.zip" | cut -f1))"
            gh release upload "$DYLIBS_TAG" "$tmp/$d.zip" --repo "$DYLIBS_REPO" --clobber
            rm -rf "$tmp"
            n=$((n + 1))
        done < <(dylibs_for "$name" "$fname" "$iosf" "$tvosf" "$ios" "$tvos")
    done < <(selected_cores "$@")
    echo "uploaded $n dylib(s) to $DYLIBS_REPO @ $DYLIBS_TAG"
}

# A runner can report download success without creating the requested file.
# Extract only the expected member and never install a partial or empty dylib.
extract_asset() {
    local archive="$1" output="$2"
    [ -s "$archive" ] && unzip -p "$archive" "${output##*/}" > "$output" && [ -s "$output" ]
}

# Public assets first: a plain HTTPS download needs no gh and no token, so a fork
# or a fresh source checkout gets the same binaries CI ships.
download() {
    local asset="$1" dir="$2"
    curl -q -fsSL --retry 3 -o "$dir/$asset" \
        "https://github.com/$DYLIBS_REPO/releases/download/$DYLIBS_TAG/$asset" 2>/dev/null &&
        extract_asset "$dir/$asset" "$dir/${asset%.zip}" && return 0
    rm -f "$dir/$asset"
    command -v gh >/dev/null 2>&1 || return 1
    gh release download "$DYLIBS_TAG" --repo "$DYLIBS_REPO" \
        --pattern "$asset" --dir "$dir" >/dev/null 2>&1 &&
        extract_asset "$dir/$asset" "$dir/${asset%.zip}"
}

cmd_fetch() {
    local n=0 missing=0
    while IFS='|' read -r name fname iosf tvosf ios tvos; do
        [ -n "$name" ] || continue
        while read -r d; do
            [ -n "$d" ] || continue
            local tmp; tmp=$(mktemp -d)
            if download "$d.zip" "$tmp"; then
                mv -f "$tmp/$d" "$MODULES_DIR/$d"
                info "fetched $d"
                n=$((n + 1))
            else
                echo "  WARNING: could not fetch or validate $d.zip from $DYLIBS_REPO @ $DYLIBS_TAG" >&2
                missing=$((missing + 1))
            fi
            rm -rf "$tmp"
        done < <(dylibs_for "$name" "$fname" "$iosf" "$tvosf" "$ios" "$tvos")
    done < <(selected_cores "$@")
    # Not ${missing:+...}: that expands whenever the var is non-EMPTY, and "0" is
    # non-empty, so a clean run reported "0 missing".
    if [ "$missing" -gt 0 ]; then
        echo "fetched $n dylib(s), $missing missing"
    else
        echo "fetched $n dylib(s)"
    fi
    # Missing assets are a real problem for a build that expects them (they are in the
    # xcfilelists), so fail rather than let the build die later with a vaguer error.
    [ "$missing" -eq 0 ] || exit 1
}

case "${1:-}" in
    upload) shift; cmd_upload "$@" ;;
    fetch)  shift; cmd_fetch "$@" ;;
    list)   cmd_list ;;
    *)      sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac

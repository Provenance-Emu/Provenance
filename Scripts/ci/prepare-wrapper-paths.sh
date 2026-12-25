#!/usr/bin/env bash
# Switching to extracted modules can leave nested engines or ignored build
# artifacts in directories Git needs empty for the initial clone.
set -euo pipefail
# Keep local recovery copies outside the tracked tree, including in linked worktrees.
backup_root=$(git rev-parse --path-format=absolute --git-common-dir)
if [[ "${GITHUB_ACTIONS:-}" == true && -n "${RUNNER_TEMP:-}" ]]; then
    backup_root=$RUNNER_TEMP
fi
backup=""
while read -r _ path; do
    case "$path" in
        PVUI|PVLibrary|PVCoreBridgeRetro|MoltenVK) ;;
        *) [[ "$path" =~ ^Cores/[A-Za-z0-9_-]+$ && ! -L Cores ]] || continue ;;
    esac
    [[ -d "$path" && ! -L "$path" ]] || continue
    [[ "$(git ls-files --stage -- "$path" | cut -f1 -d' ')" == 160000 ]] || continue
    # Never relocate an existing wrapper, even if its own repository needs repair.
    if [[ -e "$path/.git" || -L "$path/.git" ]]; then
        continue
    fi
    [[ -n "$(find "$path" -mindepth 1 -maxdepth 1 -print -quit)" ]] || continue
    if [[ -z "$backup" ]]; then
        backup=$(mktemp -d "$backup_root/wrapper-checkout.XXXXXXXX")
    fi
    echo "Preserving existing files under $path in $backup"
    # Leave nested gitfiles and the original engine gitdirs untouched. Restore
    # this directory to its old path before using relative gitfiles again.
    mv "$path" "$backup/"
    echo "Recovery: restore $backup/${path##*/} to $path on the pre-migration checkout."
done < <(git config -f .gitmodules --get-regexp '^submodule\.(wrappers/Cores/.*|PVUI|PVLibrary|PVCoreBridgeRetro|MoltenVK)\.path$')

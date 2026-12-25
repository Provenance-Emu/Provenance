#!/usr/bin/env bash
# A checkout switching from nested engine gitlinks can retain an untracked engine
# checkout in the directory Git now needs to clone the wrapper into.
set -euo pipefail
# Keep local recovery copies outside the tracked tree, including in linked worktrees.
backup_root=$(git rev-parse --path-format=absolute --git-common-dir)
if [[ "${GITHUB_ACTIONS:-}" == true && -n "${RUNNER_TEMP:-}" ]]; then
    backup_root=$RUNNER_TEMP
fi
backup=""
while read -r _ path; do
    [[ "$path" =~ ^Cores/[A-Za-z0-9_-]+$ && -d "$path" && ! -L "$path" ]] || continue
    [[ "$(git ls-files --stage -- "$path" | cut -f1 -d' ')" == 160000 ]] || continue
    # Never relocate an existing wrapper, even if its own repository needs repair.
    if [[ -e "$path/.git" || -L "$path/.git" ]]; then
        continue
    fi
    [[ -n "$(find "$path" -name .git -print -quit)" ]] || continue
    if [[ -z "$backup" ]]; then
        backup=$(mktemp -d "$backup_root/wrapper-checkout.XXXXXXXX")
    fi
    echo "Preserving prior nested checkout $path in $backup"
    # Leave nested gitfiles and the original engine gitdirs untouched. Restore
    # this directory to its old path before using relative gitfiles again.
    mv "$path" "$backup/"
    echo "Recovery: restore $backup/${path##*/} to $path on the pre-migration checkout."
done < <(git config -f .gitmodules --get-regexp '^submodule\.wrappers/Cores/.*\.path$')

#!/usr/bin/env bash
# A runner switching from nested engine gitlinks can retain an untracked engine
# checkout in the directory Git now needs to clone the wrapper into.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && -n "${RUNNER_TEMP:-}" ]] || exit 0
backup=""
while read -r key path; do
    [[ "$path" =~ ^Cores/[A-Za-z0-9_-]+$ && -d "$path" && ! -L "$path" ]] || continue
    [[ "$(git ls-files --stage -- "$path" | cut -f1 -d' ')" == 160000 ]] || continue
    if [[ -e "$path/.git" ]] && git -C "$path" rev-parse --verify HEAD >/dev/null 2>&1; then
        continue
    fi
    [[ -n "$(find "$path" -name .git -print -quit)" ]] || continue
    if [[ -z "$backup" ]]; then
        backup=$(mktemp -d "$RUNNER_TEMP/wrapper-checkout.XXXXXXXX")
    fi
    echo "Preserving prior nested checkout $path in $backup"
    mv "$path" "$backup/"
done < <(git config -f .gitmodules --get-regexp '^submodule\.wrappers/Cores/.*\.path$')

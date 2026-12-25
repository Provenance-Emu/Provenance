#!/usr/bin/env bash
set -euo pipefail
helper="$(pwd)/Scripts/ci/prepare-wrapper-paths.sh"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export GIT_ALLOW_PROTOCOL=file GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.org
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.org
export GITHUB_ACTIONS=true RUNNER_TEMP="$sandbox"
cd "$sandbox"
for repo in engine wrapper app; do
    git init -q "$repo"
    git -C "$repo" commit -qm initial --allow-empty
done
cd app
git submodule add -q ../engine Cores/PPSSPP/libretro_ppsspp
git commit -qm engine
git rm --cached -q Cores/PPSSPP/libretro_ppsspp
git config -f .gitmodules --remove-section submodule.Cores/PPSSPP/libretro_ppsspp
git config -f .gitmodules submodule.wrappers/Cores/PPSSPP.path Cores/PPSSPP
git config -f .gitmodules submodule.wrappers/Cores/PPSSPP.url "$sandbox/wrapper"
git add .gitmodules
git update-index --add --cacheinfo "160000,$(git -C ../wrapper rev-parse HEAD),Cores/PPSSPP"
bash "$helper"
test -f "$sandbox"/wrapper-checkout.*/PPSSPP/libretro_ppsspp/.git
test -d .git/modules/Cores/PPSSPP/libretro_ppsspp
git submodule update --init Cores/PPSSPP
touch Cores/PPSSPP/local
bash "$helper"
test -f Cores/PPSSPP/local
test "$(git -C Cores/PPSSPP rev-parse HEAD)" = "$(git -C ../wrapper rev-parse HEAD)"

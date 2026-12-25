#!/usr/bin/env bash
set -euo pipefail
repo_root="$(pwd)"
helper="$repo_root/Scripts/ci/prepare-wrapper-paths.sh"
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
for path in PVUI PVLibrary PVCoreBridgeRetro MoltenVK; do
    git config -f .gitmodules "submodule.$path.path" "$path"
    git config -f .gitmodules "submodule.$path.url" "$sandbox/wrapper"
    git update-index --add --cacheinfo "160000,$(git -C ../wrapper rev-parse HEAD),$path"
    mkdir -p "$path/.build"
    echo "$path" > "$path/.build/cache"
done
git add .gitmodules
git update-index --add --cacheinfo "160000,$(git -C ../wrapper rev-parse HEAD),Cores/PPSSPP"
# Exercise both paths against the old nested checkout, including local edits.
echo "uncommitted" > Cores/PPSSPP/libretro_ppsspp/local.txt
cp -R . "$sandbox/local"
bash "$helper"
test -f "$sandbox"/wrapper-checkout.*/PPSSPP/libretro_ppsspp/.git
test -d .git/modules/Cores/PPSSPP/libretro_ppsspp
git submodule update --init Cores/PPSSPP
touch Cores/PPSSPP/local
bash "$helper"
test -f Cores/PPSSPP/local
test "$(git -C Cores/PPSSPP rev-parse HEAD)" = "$(git -C ../wrapper rev-parse HEAD)"

# Local developers run make submodules without any Actions environment.
unset GITHUB_ACTIONS RUNNER_TEMP
cd "$sandbox/local"
mkdir -p Scripts/ci
cp "$helper" Scripts/ci/
make -f "$repo_root/Makefile" submodules
backup=(".git"/wrapper-checkout.*/PPSSPP)
test "$(cat "${backup[0]}/libretro_ppsspp/local.txt")" = uncommitted
cmp "${backup[0]}/libretro_ppsspp/.git" "$sandbox"/wrapper-checkout.*/PPSSPP/libretro_ppsspp/.git
test "$(git -C Cores/PPSSPP rev-parse HEAD)" = "$(git -C ../wrapper rev-parse HEAD)"
touch Cores/PPSSPP/local
make -f "$repo_root/Makefile" submodules
test -f Cores/PPSSPP/local

for path in PVUI PVLibrary PVCoreBridgeRetro MoltenVK; do
    test "$(cat .git/wrapper-checkout.*/"$path/.build/cache")" = "$path"
    test "$(git -C "$path" rev-parse HEAD)" = "$(git -C ../wrapper rev-parse HEAD)"
done

SHELL := /bin/bash

# Local secrets/config: .env is gitignored; .env.sample documents every key.
# `-include` so a missing .env is fine (CI passes real env/secrets instead).
# `export` makes the values visible to recipes (release.sh, fastlane, etc.).
-include .env
export
.PHONY: tvos-sim prepare-azahar prepare-dolphin core-git-fsmonitor dev dev-generate dev-ui dev-azahar dev-thin dev-n64 dev-dolphin dev-ppsspp dev-coreless dev-harness help ios update tvos lite ci maint maint-status maint-run-stale maint-hooks \
	generate-all regenerate-all update-all generate-cheatdb generate-contributors generate-core-lists \
	generate-default-skins generate-licenses generate-uti generate-changelog generate-systems-docs \
	lookup-databases update-cheatdb update-skin-catalog update-core-versions update-core-licenses \
	test-all test-spm test-cheatdb test-scripts \
	lint audit-localization bump-build bump-minor bump-major spm-refresh spm-validate \
	testflight testflight-tvos testflight-all release release-dry release-tag \
	_release-preflight

# --- 1Password secret resolution -------------------------------------------
# .env may hold `op://` REFERENCES rather than values (see
# Scripts/release/setup-release-secrets.py). `-include .env` above would then export the
# literal string "op://..." into release.sh, which fails in a confusing way.
# When references are present, run release.sh under `op run`, which resolves them
# into the child process environment only — never to disk, and masked in output.
ENV_HAS_OP_REFS := $(shell test -f .env && grep -qE '^[A-Za-z_][A-Za-z0-9_]*=op://' .env && echo 1)
ifeq ($(ENV_HAS_OP_REFS),1)
RELEASE_RUNNER := op run --env-file=.env --
else
RELEASE_RUNNER :=
endif

RUBY := $(shell command -v ruby 2>/dev/null)
HOMEBREW := $(shell command -v brew 2>/dev/null)
BUNDLER := $(shell command -v bundle 2>/dev/null)

default: help

# Add the following 'help' target to your Makefile
# And add help text after each target name starting with '\#\#'
# A category can be added with @category

# COLORS
GREEN  := $(shell tput -Txterm setaf 2)
YELLOW := $(shell tput -Txterm setaf 3)
WHITE  := $(shell tput -Txterm setaf 7)
RESET  := $(shell tput -Txterm sgr0)

## ----- Helper functions ------

# Pattern-rule prerequisite below: make 3.81 (macOS) skips a pattern rule whose prerequisite has no rule.
FORCE:
.PHONY: FORCE

# Helper target for declaring an external executable as a recipe dependency.
# For example,
#   `my_target: | _program_awk`
# will fail before running the target named `my_target` if the command `awk` is
# not found on the system path.
_program_%: FORCE
	@_=$(or $(shell which $* 2> /dev/null),$(error `$*` command not found. Please install `$*` and try again))

# Helper target for declaring required environment variables.
#
# For example,
#   `my_target`: | _var_PARAMETER`
#
# will fail before running `my_target` if the variable `PARAMETER` is not declared.
_var_%: FORCE
	@_=$(or $($*),$(error `$*` is a required parameter))

_tag: | _var_VERSION
	make --no-print-directory -B README.md
	git commit -am "Tagging release $(VERSION)"
	git tag -a $(VERSION) $(if $(NOTES),-m '$(NOTES)',-m $(VERSION))
# Fails fast with actionable guidance when .env uses op:// references but the
# 1Password CLI is unavailable or locked — otherwise release.sh would run with
# unresolved reference strings and fail late, after a full archive build.
.PHONY: _release-preflight
_release-preflight:
ifeq ($(ENV_HAS_OP_REFS),1)
	@command -v op >/dev/null 2>&1 || { \
		echo "error: .env uses op:// references but the 1Password CLI is not installed."; \
		echo "       brew install 1password-cli"; exit 1; }
	@# Deliberately NOT gating on `op whoami`: it exits non-zero in make's
	@# non-interactive subshell even when signed in, because it cannot surface the
	@# biometric prompt without a TTY. `op run` handles unlocking itself and
	@# reports its own auth errors clearly, so let it be the authority.
	@echo "==> Resolving secrets from 1Password (op run)"
	@# Authenticate against App Store Connect BEFORE the archive. xcodebuild only
	@# authenticates at UPLOAD, so a bad issuer ID or revoked key otherwise costs a
	@# full 30+ minute build before failing with "No Accounts with App Store Connect
	@# Access". This round-trips in seconds via notarytool.
	@$(RELEASE_RUNNER) python3 Scripts/release/setup-release-secrets.py --preflight
endif

.PHONY: _tag

_push: | _var_VERSION
	git push origin $(VERSION)
	git push origin master
.PHONY: _push

## ------ Commmands -----------

TARGET_MAX_CHAR_NUM=20
## Show help
help:
	@echo ''
	@echo 'Usage:'
	@echo '  ${YELLOW}make${RESET} ${GREEN}<target>${RESET}'
	@echo ''
	@echo 'Targets:'
	@awk '/^[a-zA-Z\-\_0-9]+:/ { \
		helpMessage = match(lastLine, /^## (.*)/); \
		if (helpMessage) { \
			helpCommand = substr($$1, 0, index($$1, ":")-1); \
			helpMessage = substr(lastLine, RSTART + 3, RLENGTH); \
			printf "  ${YELLOW}%-$(TARGET_MAX_CHAR_NUM)s${RESET} ${GREEN}%s${RESET}\n", helpCommand, helpMessage; \
		} \
	} \
	{ lastLine = $$0 }' \
	$(MAKEFILE_LIST) | LC_ALL=C sort

## Install dependencies.
setup: \
	pre_setup \
	check_for_ruby \
	check_for_homebrew \
	update_homebrew \
	install_bundler_gem \
	install_ruby_gems

pull_request: \
	test \
	codecov_upload \
	danger

pre_setup:
	$(info Project setup…)

check_for_ruby:
	$(info Checking for Ruby…)

ifeq ($(RUBY),)
	$(error Ruby is not installed.)
endif

check_for_homebrew:
	$(info Checking for Homebrew…)

ifeq ($(HOMEBREW),)
	$(error Homebrew is not installed)
endif

update_homebrew:
	$(info Updating Homebrew…)

	brew update

install_swift_lint:
	$(info Install swiftlint…)

	brew unlink swiftlint || true
	brew install swiftlint
	brew link --overwrite swiftlint

install_bundler_gem:
	$(info Checking and installing bundler…)

ifeq ($(BUNDLER),)
	gem install bundler -v '~> 1.17'
else
	gem update bundler '~> 1.17'
endif

install_ruby_gems:
	$(info Installing Ruby gems…)

	bundle install

pull:
	$(info Pulling new commits…)

	git stash push || true
	git pull
	git stash pop || true

## -- Source Code Tasks --

## Pull upstream and update 3rd party frameworks
update: pull submodules install_ruby_gems

submodules:
	$(info Updating submodules…)

	bash Scripts/ci/prepare-wrapper-paths.sh
	git submodule update --init --recursive

## -- QA Task Runners --

codecov_upload:
	curl -s https://codecov.io/bash | bash

danger:
	bundle exec danger

## -- Fastlane Testing --

## Run test on all targets (via fastlane)
test:
	bundle exec fastlane test

## -- Building --

## Fast CI simulator build (no cores, no code signing). EXCLUDED_ARCHS as an
## argument also reaches package targets, which Build.xcconfig cannot.
lite:
	$(MAKE) prepare-azahar prepare-dolphin AZAHAR_SLICE=ios-sim DOLPHIN_SLICE=ios-sim
	$(info Building Provenance-CI for iOS Simulator…)

	xcodebuild build \
		-workspace Provenance.xcworkspace \
		-scheme "Provenance-CI" \
		-destination "generic/platform=iOS Simulator" \
		-skipPackagePluginValidation \
		-skipMacroValidation \
		EXCLUDED_ARCHS=x86_64 \
		CODE_SIGNING_ALLOWED=NO \
		| xcbeautify || xcodebuild build \
		-workspace Provenance.xcworkspace \
		-scheme "Provenance-CI" \
		-destination "generic/platform=iOS Simulator" \
		-skipPackagePluginValidation \
		-skipMacroValidation \
		EXCLUDED_ARCHS=x86_64 \
		CODE_SIGNING_ALLOWED=NO

## Alias for lite (CI build)
ci: lite

developer_ios:
	$(info Building iOS for Developer profile…)

	bundle exec fastlane build_developer scheme:Provenance-Release

developer_tvos:
	$(info Building tvOS for Developer profile…)

	bundle exec fastlane build_developer scheme:ProvenanceTV-Release

## Update & build for iOS
ios: | update developer_ios

## Update & build for tvOS
tvos: | update developer_tvos

## Build the unified app and Top Shelf for Apple Silicon tvOS Simulator.
## A device release can replace Azahar's bundle with a single device slice.
## Prepare both native dependencies before Xcode resolves binary targets.
tvos-sim: submodules
	$(MAKE) prepare-azahar AZAHAR_SLICE=tvos-sim
	python3 Cores/Dolphin/dolphin-ios/Tools/core/fetch_core.py
	xcodebuild build -workspace Provenance.xcworkspace -scheme "Provenance (AppStore)" -configuration Debug \
		-destination "generic/platform=tvOS Simulator" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGN_IDENTITY=-

## Open the workspace
open: prepare-azahar prepare-dolphin
	open Provenance.xcworkspace

## Dev workspace (Tuist; see docs/superpowers/specs/2026-10-10-dev-workspace-design.md)
TUIST ?= mise exec -- tuist
DEV_WORKSPACE := Provenance-Dev.xcworkspace
DEV_DERIVED ?= $(CURDIR)/build/dev-dd
DEV_DESTINATION ?= generic/platform=iOS Simulator

# Cores whose build_slice.py output must exist before `tuist generate`: Tuist reads .prebuilt
# xcframeworks eagerly, and SwiftPM refuses to load a package with a missing .binaryTarget (Dolphin).
# A Run Script phase is too late for either, so this Makefile step is the producer. For Dolphin,
# build_slice.py repacks PVlibDolphin.xcframework from whichever slices exist; the xcframework only
# gains a slice when you build it, so `make dev-dolphin` for iOS then tvOS needs DOLPHIN_SLICE per run.
# Slice-cache xcframeworks (.prebuilt links, package binary targets such as PVlibAzahar) must exist
# before `tuist generate`: Tuist and Xcode resolve them before any build phase runs. `--xcframework`
# packs every slice built so far, so run once per slice you need (device: DEV_SLICE=ios).
# Azahar is referenced by the generated workspace, so its binary must exist even for other focused apps.
# Shipping Xcode needs the native binary before package resolution too.
# A repeat run compares cheap inputs with this checkout's last preparation and skips the
# working-tree scan (minutes on a cold disk). STRICT=1 rescans: use it after editing engine
# sources in place, since uncommitted edits are only seen by the scan.
AZAHAR_SLICE ?= ios
# REMOTE=1 builds a missing slice on the Studio (studio-cable, then studio-runner); REMOTE=<host> picks one.
CORE_PREPARE_FLAGS = --xcframework $(if $(STRICT),--strict,) $(if $(filter 1,$(REMOTE)),--remote,$(if $(REMOTE),--remote=$(REMOTE),))
prepare-azahar:
	$(info Preparing the Azahar native library ($(AZAHAR_SLICE))…)
	python3 Scripts/cores/build_slice.py azahar $(AZAHAR_SLICE) $(CORE_PREPARE_FLAGS)

prepare-dolphin:
	$(info Preparing the Dolphin native library ($(DOLPHIN_SLICE))…)
	python3 Scripts/cores/build_slice.py dolphin $(DOLPHIN_SLICE) $(CORE_PREPARE_FLAGS)

## Per machine: git file-system monitor + untracked cache in the Azahar and Dolphin
## submodules, so `git status` (and STRICT=1 preparation) stops walking their trees
core-git-fsmonitor:
	@for repo in Cores/Azahar/azahar Cores/Dolphin/dolphin-ios; do \
		echo "core-git-fsmonitor: $$repo"; \
		git -C $$repo config core.untrackedCache true && git -C $$repo config core.fsmonitor true && \
		git -C $$repo submodule foreach --quiet --recursive \
			'git config core.untrackedCache true && git config core.fsmonitor true' || exit 1; \
	done

DEV_PREBUILT_CORES ?= azahar
DEV_SLICE ?= ios-sim
# Extra xcodebuild arguments (build settings) for _dev-build.
DEV_BUILD_SETTINGS ?=
dev-generate:
	@for core in $(sort $(DEV_PREBUILT_CORES)); do python3 Scripts/cores/build_slice.py $$core $(DEV_SLICE) --xcframework || exit 1; done
	$(TUIST) generate --no-open

dev: dev-generate
	open $(DEV_WORKSPACE)

# Build one focused app: make _dev-build DEV_SCHEME=Provenance-Dev-UI
# EXCLUDED_ARCHS=x86_64: Intel is unsupported; as an xcodebuild argument it also reaches the
# package targets (DevSettings' copy covers only the app target).
_dev-build: dev-generate
	xcodebuild build \
		-workspace $(DEV_WORKSPACE) \
		-scheme "$(DEV_SCHEME)" \
		-destination "$(DEV_DESTINATION)" \
		-derivedDataPath "$(DEV_DERIVED)" \
		-skipPackagePluginValidation \
		-skipMacroValidation \
		EXCLUDED_ARCHS=x86_64 \
		$(DEV_BUILD_SETTINGS)

dev-ui:
	$(MAKE) _dev-build DEV_SCHEME=Provenance-Dev-UI

# Device: make dev-azahar DEV_SLICE=ios DEV_DESTINATION="generic/platform=iOS"
# (every dev app is arm64-only on simulators via DevSettings, so no ARCHS override is needed).
dev-azahar:
	$(MAKE) _dev-build DEV_SCHEME=Provenance-Dev-Azahar DEV_PREBUILT_CORES="azahar $(DEV_PREBUILT_CORES)"

dev-thin:
	$(MAKE) _dev-build DEV_SCHEME=Provenance-Dev-Thin

dev-n64:
	$(MAKE) _dev-build DEV_SCHEME=Provenance-Dev-N64

dev-coreless:
	$(MAKE) _dev-build DEV_SCHEME=Provenance-Dev-Coreless

## Dolphin is device only (PVlibDolphin has no usable simulator build). The Dolphin app is opt-in
## (TUIST_DEV_DOLPHIN) so a clean checkout, and CI, never load a package whose xcframework is missing.
##   make dev-dolphin                                   # iOS device
##   make dev-dolphin DOLPHIN_SLICE=tvos DOLPHIN_DESTINATION=generic/platform=tvOS
DOLPHIN_SLICE ?= ios
DOLPHIN_DESTINATION ?= generic/platform=iOS
## Native PPSSPP compiles entirely through SwiftPM; bundled FFmpeg archives are device-only.
dev-ppsspp:
	TUIST_DEV_PPSSPP=1 $(MAKE) _dev-build DEV_SCHEME=Provenance-Dev-PPSSPP DEV_DESTINATION="generic/platform=iOS"

dev-emuthree:
	TUIST_DEV_EMUTHREE=1 $(MAKE) _dev-build DEV_SCHEME=Provenance-Dev-EmuThree DEV_DESTINATION="generic/platform=iOS"

dev-dolphin:
	TUIST_DEV_DOLPHIN=1 $(MAKE) _dev-build DEV_SCHEME=Provenance-Dev-Dolphin DEV_PREBUILT_CORES="azahar dolphin" \
		DEV_SLICE=$(DOLPHIN_SLICE) DEV_DESTINATION="$(DOLPHIN_DESTINATION)"

## Run the dev harness on the booted simulator:
##   make dev-harness ROM=path/to/rom [TARGET=ui|azahar] [FRAMES=300] [CORE=com.provenance.core.stella]
## Provenance-Dev-Thin is device-only (libretro dylibs don't load in the simulator).
## Thin on a device: run Provenance-Dev-Thin from Xcode with scheme arguments
##   -PVHarnessROM Documents/<rom> -PVHarnessFrames 300
## after copying the ROM into the app's Documents (Files app or Xcode's Devices window), then
## download the container and read Documents/Harness/<timestamp>/.
TARGET ?= ui
FRAMES ?= 300
CORE ?=
dev-harness: | _var_ROM
	DEV_DERIVED="$(DEV_DERIVED)" Scripts/dev/run_harness.sh "$(ROM)" "$(TARGET)" "$(FRAMES)" "$(CORE)"

## Fetch the PVLookup databases pinned in Scripts/lookup/databases.lock.json into LookupDatabases/
lookup-databases:
	@bash Scripts/lookup/fetch-lookup-databases.sh Scripts/lookup/databases.lock.json LookupDatabases

# Uses MD5 cross-referencing from DAT files for ROM hash lookup support.
# Note: libretro only ships cheats under a subset of systems in cht/; see
# Scripts/generators/generate_cheatdb.py (SYSTEM_SHORT_NAMES / upstream comment).
# The app no longer builds with this output: it bundles the libretro_cheats.sqlite.zip pinned in
# Scripts/lookup/databases.lock.json. Publish a new one as an asset on a databases-YYYY-MM-DD
# release of Provenance-Emu/PVLookup, then update the lock file.
## Regenerate the libretro cheat database into build/cheatdb/ (a PVLookup release asset)
update-cheatdb:
	$(info Generating libretro cheat database…)
	rm -rf /tmp/libretro-database build/cheatdb
	mkdir -p build/cheatdb
	git clone --depth=1 https://github.com/libretro/libretro-database.git /tmp/libretro-database
	python3 Scripts/generators/generate_cheatdb.py /tmp/libretro-database/cht/ \
		--dat-dir /tmp/libretro-database \
		--output build/cheatdb/libretro_cheats.sqlite
	rm -rf /tmp/libretro-database

## Scrape community Delta skin sites and generate catalog.json
update-skin-catalog:
	$(info Scraping Delta skin catalogs…)
	@if [ ! -d /tmp/scraper-venv ]; then \
		python3 -m venv /tmp/scraper-venv; \
	fi
	/tmp/scraper-venv/bin/pip install -q -r Scripts/generators/requirements-scraper.txt
	/tmp/scraper-venv/bin/python3 Scripts/generators/scrape_skin_catalog.py \
		--source all \
		--skip-validation \
		--output Scripts/generators/catalog_seed.json
	cp Scripts/generators/catalog_seed.json PVUI/Sources/PVUIBase/Resources/catalog_seed.json

## -- Maintenance --

## Maintenance dashboard: stale jobs, run buttons, unregistered scripts
maint:
	python3 Scripts/maint/maint.py serve

## Show stale maintenance jobs (add ARGS=--all for on-demand ones)
maint-status:
	python3 Scripts/maint/maint.py status $(ARGS)

## Run every stale job that is safe to automate
maint-run-stale:
	python3 Scripts/maint/maint.py run --stale --auto-only

## Install the report-only git hook (post-merge / post-checkout)
maint-hooks:
	python3 Scripts/maint/maint.py hooks install

## -- Code Generation --

## Run all code generators (regenerates committed source: docs, core lists, skins, licenses, UTIs, changelog, systems docs)
generate-all: generate-contributors generate-core-lists generate-default-skins generate-licenses generate-uti generate-changelog generate-systems-docs

## Run all upstream data updaters that refresh committed source (core versions + licenses, skin catalog)
update-all: update-core-versions update-core-licenses update-skin-catalog

# Updates run first because generators read what updaters write (generate-licenses reads Core.plist).
# Excludes update-cheatdb (builds a PVLookup release asset) and lookup-databases (gitignored, fetched at build time).
## Run every committed-source updater then every generator in one go
regenerate-all: update-all generate-all

## Generate CONTRIBUTORS.md from git history
generate-contributors:
	$(info Generating contributors…)
	python3 Scripts/generators/generate_contributors.py

## Generate libretro core URL lists from cores.yml manifest
generate-core-lists:
	$(info Generating core lists…)
	python3 Scripts/generators/generate_core_lists.py generate

## Validate core lists match manifest (dry run)
validate-core-lists:
	$(info Validating core lists…)
	python3 Scripts/generators/generate_core_lists.py validate

## Generate default DeltaSkin bundles for physical controllers
generate-default-skins:
	$(info Generating default skins…)
	python3 Scripts/generators/generate_default_skins.py

## Generate license manifest from Core.plist + SPM dependencies
generate-licenses:
	$(info Generating license manifest…)
	python3 Scripts/generators/generate_licenses.py

## Check licenses are up-to-date (CI validation, no writes)
check-licenses:
	$(info Checking license manifest…)
	python3 Scripts/generators/generate_licenses.py --check

## Generate UTI/MIME type declarations for Info.plist
generate-uti:
	$(info Generating UTI declarations…)
	python3 Scripts/generators/generate_uti_declarations.py

## Generate changelog entries from conventional commits
generate-changelog:
	$(info Generating changelog…)
	git log --oneline --no-merges $$(git describe --tags --abbrev=0 2>/dev/null || echo HEAD~50)..HEAD --format="%s" > /tmp/raw_commits.txt
	python3 Scripts/generators/changelog_generate_entries.py
	python3 Scripts/generators/changelog_update_file.py

## Update core version strings in Core.plist from source
update-core-versions:
	$(info Updating core versions…)
	python3 Scripts/generators/update_core_versions.py --fix

## Validate core versions are up-to-date (CI, no writes)
check-core-versions:
	$(info Checking core versions…)
	python3 Scripts/generators/update_core_versions.py

## Sync RetroArch Core.plist license data from libretro .info files
update-core-licenses:
	$(info Updating core licenses…)
	python3 CoresRetro/RetroArch/scripts/update_core_licenses.py

## Generate systems markdown tables from systems.plist
generate-systems-docs:
	$(info Generating systems documentation…)
	python3 Scripts/generators/systems.py PVLibrary/Sources/PVLibrary/Resources/systems.plist

## -- Testing --

## Run all tests (SPM modules + script tests)
test-all: test-spm test-scripts

## Build and test all standalone SPM modules (Tier 0-2)
test-spm:
	$(info Running SPM module validation…)
	Scripts/audits/spm-validate.sh

## Build and test a single SPM module (usage: make test-module MODULE=PVSettings)
test-module: | _var_MODULE
	$(info Testing $(MODULE)…)
	Scripts/audits/spm-validate.sh $(MODULE)

## Run Python script unit tests
test-scripts:
	$(info Running script tests…)
	python3 -m pytest Scripts/tests/test_generate_cheatdb_dat.py -v

## Run cheatdb DAT parser tests
test-cheatdb:
	$(info Running cheatdb tests…)
	python3 Scripts/tests/test_generate_cheatdb_dat.py

## -- Linting & Auditing --

## Run SwiftLint on the project
lint:
	$(info Running SwiftLint…)
	swiftlint lint --config .swiftlint.yml

## Audit localization coverage
audit-localization:
	$(info Auditing localization…)
	Scripts/audits/audit_localization.sh

## -- Version Management --

## Bump build number in Build.xcconfig
bump-build:
	$(info Bumping build number…)
	Scripts/release/bump-version.sh --build

## Bump minor version in Build.xcconfig
bump-minor:
	$(info Bumping minor version…)
	Scripts/release/bump-version.sh --minor

## Bump major version in Build.xcconfig
bump-major:
	$(info Bumping major version…)
	Scripts/release/bump-version.sh --major

## Set specific marketing version (usage: make set-version VERSION=3.5.0)
set-version: | _var_VERSION
	Scripts/release/bump-version.sh --set-marketing $(VERSION)

## -- Release / TestFlight --
# Wraps Scripts/release/release.sh. Build number auto-bumps to an epoch timestamp inside the
# script, injected into Build.xcconfig and restored on exit — no commit, no manual bump.
# TestFlight needs ASC_API_KEY_ID, ASC_API_ISSUER_ID, ASC_API_KEY_PATH in the environment.

## Archive + auto-bump build + upload iOS to TestFlight
testflight: _release-preflight
	$(RELEASE_RUNNER) Scripts/release/release.sh --channel testflight --platform ios

## Archive + auto-bump build + upload tvOS to TestFlight
testflight-tvos: _release-preflight
	$(RELEASE_RUNNER) Scripts/release/release.sh --channel testflight --platform tvos

## Archive + upload both iOS and tvOS to TestFlight
testflight-all: _release-preflight
	$(RELEASE_RUNNER) Scripts/release/release.sh --channel testflight --platform all

## Build + publish all channels (TestFlight + GitHub release)
release:
	$(RELEASE_RUNNER) Scripts/release/release.sh --channel all

## Print release actions without executing (dry-run)
release-dry:
	$(RELEASE_RUNNER) Scripts/release/release.sh --channel all --dry-run

## -- Aliases --

## Repair missing locked SwiftPM tags and revisions without resetting caches (DRY_RUN=1 to preview)
spm-refresh:
	python3 Scripts/dev/refresh_spm.py $(if $(filter 1,$(DRY_RUN)),--dry-run)


## Alias: validate standalone SPM modules
spm-validate: test-spm

## tag and release to github (legacy fastlane/tag flow; see `release` for TestFlight)
release-tag: | _var_VERSION
	@if ! git diff --quiet HEAD; then \
		( $(call _error,refusing to release with uncommitted changes) ; exit 1 ); \
	fi
	test
	package
	make --no-print-directory _tag VERSION=$(VERSION)
	make --no-print-directory _push VERSION=$(VERSION)

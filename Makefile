# NeoMac build entry points. See specs/PLAN.md.

SHELL     := /bin/bash
DERIVED   := DerivedData
CONFIG    ?= Debug
APP       := $(DERIVED)/Build/Products/$(CONFIG)/NeoMac.app
XCODEBUILD = xcodebuild -project NeoMac.xcodeproj -scheme NeoMac \
             -configuration $(CONFIG) -derivedDataPath $(DERIVED) \
             -destination 'platform=macOS,arch=arm64'

.PHONY: icon install perf-run coverage licenses license-check fetch-nvim fetch-fixtures verify-nvim test release-check perf app run self-test lint clean

## Download the pinned Neovim release into Vendor/nvim (checksum verified).
fetch-nvim:
	scripts/fetch-nvim.sh

## Download the tree-sitter grammar that verify-nvim compiles (checksum verified).
fetch-fixtures:
	scripts/fetch-test-fixtures.sh

## Check the Neovim inside the debug app against SPEC.md BUND-2: hardened runtime,
## working LuaJIT, and loading a parser compiled on this machine.
verify-nvim: app
	scripts/verify-bundled-nvim.sh

## Run the package tests. Fetches the pinned Neovim first if it is not already
## there, because the integration tests run against it.
test: fetch-nvim
	swift test

## The test gate for a release: the whole suite must pass with no test skipped, so a
## machine that cannot run some tests (no GPU, for instance) cannot pass a release.
release-check: fetch-nvim
	@swift test 2>&1 | tee .build/release-check.log; \
	status=$${PIPESTATUS[0]}; \
	if [ $$status -ne 0 ]; then echo "release-check: tests failed"; exit $$status; fi; \
	if grep -Eq " skipped(\.|:|$$)" .build/release-check.log; then \
	  echo "release-check: some tests were skipped:"; \
	  grep -E " skipped(\.|:|$$)" .build/release-check.log; exit 1; \
	fi; \
	echo "release-check: all tests ran and passed"
	@scripts/requirements-coverage.py --check

## Write docs/requirements-coverage.md: every requirement and what checks it (TEST-3).
coverage:
	scripts/requirements-coverage.py

## Run the performance tests in a release build; their limits apply only there.
perf: fetch-nvim
	swift test -c release --filter Perf

## Measure PERF-1 to PERF-8 (but PERF-5) on this machine with a release build. Takes
## about four minutes, with the NeoMac window in front throughout.
perf-run: fetch-nvim
	scripts/perf/collect.sh Release

## Generate the Xcode project and build NeoMac.app.
app:
	xcodegen generate --quiet
	$(XCODEBUILD) build

## Build and launch the app.
run: app
	open $(APP)

## Launch the debug app, have it type into its own window, and save what it shows
## to SELF_TEST_DIR/frame.png with a report beside it, and pictures of richer
## scenes (scene-*.png) to look at. A self-test launch always starts Neovim with
## --clean and keeps settings of its own, so it never touches a real configuration.
SELF_TEST_DIR ?= $(DERIVED)/self-test
self-test: app
	rm -rf $(SELF_TEST_DIR) && mkdir -p $(SELF_TEST_DIR)
	NEOMAC_SELF_TEST="$(abspath $(SELF_TEST_DIR))" $(APP)/Contents/MacOS/NeoMac
	cat $(SELF_TEST_DIR)/report.txt

## Collect the bundled license texts again, after changing the Neovim version.
licenses:
	scripts/collect-licenses.sh

## Check that a license text is bundled for every component of the pinned Neovim.
license-check:
	scripts/license-inventory.sh

## Draw the app icon again at every size (scripts/make-icon.swift).
icon:
	swift scripts/make-icon.swift

## Build the release app and put it in /Applications, replacing the copy there. It is
## signed ad hoc: for use on this Mac, not for giving to anyone (see scripts/release.sh).
install: fetch-nvim
	$(MAKE) app CONFIG=Release
	rm -rf /Applications/NeoMac.app
	ditto $(DERIVED)/Build/Products/Release/NeoMac.app /Applications/NeoMac.app
	@echo "Installed /Applications/NeoMac.app"

## Check formatting and lint rules.
lint:
	swift format lint --strict --recursive Sources Tests App Package.swift

clean:
	rm -rf .build $(DERIVED) NeoMac.xcodeproj

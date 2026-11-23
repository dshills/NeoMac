# NeoMac build entry points. See specs/PLAN.md.

DERIVED   := DerivedData
CONFIG    ?= Debug
APP       := $(DERIVED)/Build/Products/$(CONFIG)/NeoMac.app
XCODEBUILD = xcodebuild -project NeoMac.xcodeproj -scheme NeoMac \
             -configuration $(CONFIG) -derivedDataPath $(DERIVED) \
             -destination 'platform=macOS,arch=arm64'

.PHONY: fetch-nvim test perf app run lint clean

## Download the pinned Neovim release into Vendor/nvim (checksum verified).
fetch-nvim:
	scripts/fetch-nvim.sh

## Run the package tests. Fetches the pinned Neovim first if it is not already
## there, because the integration tests run against it.
test: fetch-nvim
	swift test

## Run the performance tests in a release build; their limits apply only there.
perf: fetch-nvim
	swift test -c release --filter Perf

## Generate the Xcode project and build NeoMac.app.
app:
	xcodegen generate --quiet
	$(XCODEBUILD) build

## Build and launch the app.
run: app
	open $(APP)

## Check formatting and lint rules.
lint:
	swift format lint --strict --recursive Sources Tests App Package.swift

clean:
	rm -rf .build $(DERIVED) NeoMac.xcodeproj

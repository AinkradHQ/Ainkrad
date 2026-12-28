# apps/mac — SwiftUI macOS app. The Xcode project is generated from project.yml.
APP := AinkradMac
# AinkradKit generates its API client with a SwiftPM build plugin; xcodebuild needs it trusted.
XCB := xcodebuild -project $(APP).xcodeproj -scheme $(APP) -destination 'platform=macOS,arch=$(shell uname -m)' -quiet -skipPackagePluginValidation
# CI keeps Xcode's build folder between runs; locally it stays in Xcode's own DerivedData.
XCB += $(if $(DERIVED_DATA),-derivedDataPath $(DERIVED_DATA))
.PHONY: generate editor build test lint fmt dev release clean

generate: editor ; xcodegen generate --quiet
# Lore's web note editor page (packages/ts/editor), bundled as a resource. Needs Node and pnpm; offline once the pnpm
# store has the locked versions.
editor: ; @$(MAKE) -C ../../packages/ts/editor --no-print-directory build
build: generate ; $(XCB) build
test:  generate ; $(if $(FILTER),$(error a test filter isn't supported for Swift apps yet; run: ak test <part>))$(XCB) test
lint:  ; swift format lint --strict -r Sources Tests
fmt:   ; swift format -i -r Sources Tests
# relaunch <app path>: quits a running copy of that build, then opens it. SIGTERM, which the app's quit flow takes
# without asking (Lore's last typing still reaches Core). `open` only brings a running copy forward, so it is quit
# first; Launch Services needs a moment to notice it has gone (error -600 meanwhile), so `open` is retried. A copy at
# another path (the other of `ak dev mac` and `ak mac release`) shares the bundle id and Keychain: it refuses then.
define relaunch
	@app="$(1)"; \
	other="$$(pgrep -fl '/Ainkrad.app/Contents/MacOS/Ainkrad' | grep -vF "$$app/Contents/MacOS/" || true)"; \
	if [ -n "$$other" ]; then echo "Another Ainkrad copy is running. Quit it first, then run this again:"; \
		echo "$$other"; exit 1; fi; \
	if pkill -TERM -f "$$app/Contents/MacOS/"; then \
		echo "Quitting the running copy"; \
		for i in $$(seq 1 20); do pgrep -f "$$app/Contents/MacOS/" >/dev/null || break; sleep 0.5; done; \
	fi; \
	echo "Opening $$app"; \
	for i in 1 2 3 4 5; do open "$$app" 2>/dev/null && exit 0; sleep 1; done; open "$$app"
endef

dev: build
	$(call relaunch,$$($(XCB) -showBuildSettings | awk '/ BUILT_PRODUCTS_DIR /{print $$3}')/Ainkrad.app)
# `ak mac release`: the fast build for daily use. Release (optimised) into its own build folder, then quit a copy of it
# still running and open it. Same bundle id and signing as `ak dev mac`, so pairing and the Keychain behave the same.
# The app carries its own `ainkrad` (Contents/Helpers), which agent logins run; adding it means signing again, ad hoc
# like Xcode, keeping the app's entitlements.
RELEASE_DD := build/release
RELEASE_APP := $(CURDIR)/$(RELEASE_DD)/Build/Products/Release/Ainkrad.app
release: generate
	cargo build --release -p ainkrad-cli --manifest-path ../../config/rust/Cargo.toml
	@xcodebuild -project $(APP).xcodeproj -scheme $(APP) -destination 'platform=macOS,arch=$(shell uname -m)' -quiet \
		-skipPackagePluginValidation -configuration Release -derivedDataPath $(RELEASE_DD) build
	mkdir -p "$(RELEASE_APP)/Contents/Helpers"
	cp ../../config/rust/target/release/ainkrad "$(RELEASE_APP)/Contents/Helpers/ainkrad"
	codesign --force --sign - "$(RELEASE_APP)/Contents/Helpers/ainkrad"
	codesign --force --sign - --preserve-metadata=entitlements,requirements,flags "$(RELEASE_APP)"
	$(call relaunch,$(RELEASE_APP))
clean: ; rm -rf $(APP).xcodeproj build

# apps/mac — SwiftUI macOS app. The Xcode project is generated from project.yml.
APP := AinkradMac
# AinkradKit generates its API client with a SwiftPM build plugin; xcodebuild needs it trusted.
XCB := xcodebuild -project $(APP).xcodeproj -scheme $(APP) -destination 'platform=macOS,arch=$(shell uname -m)' -quiet -skipPackagePluginValidation
# CI keeps Xcode's build folder between runs; locally it stays in Xcode's own DerivedData.
XCB += $(if $(DERIVED_DATA),-derivedDataPath $(DERIVED_DATA))
.PHONY: generate editor build test lint fmt dev clean

generate: editor ; xcodegen generate --quiet
# Lore's web note editor page (packages/ts/editor), bundled as a resource. Needs Node and pnpm; offline once the pnpm
# store has the locked versions.
editor: ; @$(MAKE) -C ../../packages/ts/editor --no-print-directory build
build: generate ; $(XCB) build
test:  generate ; $(if $(FILTER),$(error a test filter isn't supported for Swift apps yet; run: ak test <part>))$(XCB) test
lint:  ; swift format lint --strict -r Sources Tests
fmt:   ; swift format -i -r Sources Tests
# `open` only brings a running copy forward, so the copy built here is quit first (an installed Ainkrad is left alone).
# Launch Services needs a moment to notice it has gone (error -600 meanwhile), so `open` is retried.
dev: build
	@app="$$($(XCB) -showBuildSettings | awk '/ BUILT_PRODUCTS_DIR /{print $$3}')/Ainkrad.app"; \
	if pkill -f "$$app/Contents/MacOS/"; then \
		echo "Quitting the running dev copy"; \
		for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$$app/Contents/MacOS/" >/dev/null || break; sleep 0.5; done; \
	fi; \
	for i in 1 2 3 4 5; do open "$$app" 2>/dev/null && exit 0; sleep 1; done; open "$$app"
clean: ; rm -rf $(APP).xcodeproj build

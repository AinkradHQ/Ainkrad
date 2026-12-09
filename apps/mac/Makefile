# apps/mac — SwiftUI macOS app. The Xcode project is generated from project.yml.
APP := AinkradMac
# AinkradKit generates its API client with a SwiftPM build plugin; xcodebuild needs it trusted.
XCB := xcodebuild -project $(APP).xcodeproj -scheme $(APP) -destination 'platform=macOS,arch=$(shell uname -m)' -quiet -skipPackagePluginValidation
.PHONY: generate build test lint fmt dev clean

generate: ; xcodegen generate --quiet
build: generate ; $(XCB) build
test:  generate ; $(if $(FILTER),$(error a test filter isn't supported for Swift apps yet; run: ak test <part>))$(XCB) test
lint:  ; swift format lint --strict -r Sources Tests
fmt:   ; swift format -i -r Sources Tests
dev:   build ; open "$$($(XCB) -showBuildSettings | awk '/ BUILT_PRODUCTS_DIR /{print $$3}')/Ainkrad.app"
clean: ; rm -rf $(APP).xcodeproj build

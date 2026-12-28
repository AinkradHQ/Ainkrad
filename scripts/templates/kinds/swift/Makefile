# apps/{{name}} — SwiftUI macOS app. The Xcode project is generated from project.yml.
APP := Ainkrad{{Name}}
XCB := xcodebuild -project $(APP).xcodeproj -scheme $(APP) -destination 'platform=macOS' -quiet
.PHONY: generate build test lint fmt dev clean

generate: ; xcodegen generate --quiet
build: generate ; $(XCB) build
test:  generate ; $(if $(FILTER),$(error a test filter isn't supported for Swift apps yet; run: ak test <part>))$(XCB) test
lint:  ; swift format lint --strict -r App Tests
fmt:   ; swift format -i -r App Tests
dev:   build ; open "$$($(XCB) -showBuildSettings | awk '/ BUILT_PRODUCTS_DIR /{print $$3}')/$(APP).app"
clean: ; rm -rf $(APP).xcodeproj build

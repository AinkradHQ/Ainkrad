# packages/swift/kit — AinkradKit: endpoint, token, generated Core client, event stream, session timeline.
.PHONY: build test lint fmt dev clean ios

build: ; swift build
test:  ; swift test $(if $(FILTER),--filter $(FILTER))$(if $(SKIP_IOS),, && $(MAKE) ios)
# iOS reuses the package (M6): keep it compiling. The OpenAPI generator is a build plugin, which
# xcodebuild runs only when told to trust it.
ios:   ; xcodebuild -quiet -scheme AinkradKit -destination 'generic/platform=iOS' -derivedDataPath .build/ios -skipPackagePluginValidation build
lint:  ; swift format lint --strict -r Sources Tests
fmt:   ; swift format -i -r Sources Tests
dev:   ; @echo "AinkradKit is a library: nothing to run"
clean: ; rm -rf .build

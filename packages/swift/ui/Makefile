# packages/swift/ui — AinkradUI, the design system: components, tokens and the gallery (Debug).
.PHONY: build test lint fmt dev clean tokens ios

build: ; swift build
test:  ; swift test $(if $(FILTER),--filter $(FILTER))$(if $(SKIP_IOS),, && $(MAKE) ios)
# iOS reuses the package (M6): keep it compiling.
ios:   ; xcodebuild -quiet -scheme AinkradUI -destination 'generic/platform=iOS' -derivedDataPath .build/ios build
lint:  ; swift format lint --strict -r Sources Tests
fmt:   ; swift format -i -r Sources Tests
dev:   ; @echo "AinkradUI is a library: nothing to run"
clean: ; rm -rf .build
tokens: ; python3 tokens/build.py && swift format -i Sources/AinkradUI/Foundations/Tokens.swift

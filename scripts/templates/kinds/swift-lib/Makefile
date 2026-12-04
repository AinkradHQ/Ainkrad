# packages/swift/{{name}} — shared Swift package Ainkrad{{Name}}.
.PHONY: build test lint fmt dev clean

build: ; swift build
test:  ; swift test
lint:  ; swift format lint --strict -r Sources Tests
fmt:   ; swift format -i -r Sources Tests
dev:   ; @echo "Ainkrad{{Name}} is a library: nothing to run"
clean: ; rm -rf .build

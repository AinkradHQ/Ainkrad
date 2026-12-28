# packages/ts/{{name}} — shared web package @ainkrad/{{name}}.
.PHONY: build test lint fmt dev clean

build: ; pnpm install && pnpm build
test:  ; pnpm run --if-present test $(FILTER)
lint:  ; pnpm run --if-present lint
fmt:   ; pnpm run --if-present fmt
dev:   ; @echo "@ainkrad/{{name}} is a library: nothing to run"
clean: ; rm -rf dist node_modules

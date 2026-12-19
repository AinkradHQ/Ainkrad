# packages/ts/editor — shared web package @ainkrad/editor.
.PHONY: build test lint fmt dev clean

# The lockfile is the pin: never re-resolved here, and the network is only asked for what the store lacks.
build: ; pnpm install --frozen-lockfile --prefer-offline --silent && pnpm build
test:  ; pnpm install --frozen-lockfile --prefer-offline --silent && pnpm run --if-present test $(FILTER)
lint:  ; pnpm install --frozen-lockfile --prefer-offline --silent && pnpm run --if-present lint
fmt:   ; pnpm run --if-present fmt
dev:   ; @echo "@ainkrad/editor is a library: nothing to run"
clean: ; rm -rf dist node_modules

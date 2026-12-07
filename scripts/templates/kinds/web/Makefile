# apps/{{name}} — web app (Vite + React + TypeScript).
.PHONY: build test lint fmt dev clean

build: ; pnpm install && pnpm build
test:  ; pnpm run --if-present test $(FILTER)
lint:  ; pnpm run --if-present lint
fmt:   ; pnpm run --if-present fmt
dev:   ; pnpm dev
clean: ; rm -rf dist node_modules

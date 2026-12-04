# apps/{{name}} — Laravel Rust app with its own Cargo workspace.
.PHONY: build test lint fmt dev clean

build: ; cargo build
test:  ; cargo test
lint:  ; cargo fmt --check && cargo clippy --all-targets -- -D warnings && npm ci && npm run check
fmt:   ; cargo fmt
dev:   ; laravel dev
clean: ; cargo clean && rm -rf node_modules public/build

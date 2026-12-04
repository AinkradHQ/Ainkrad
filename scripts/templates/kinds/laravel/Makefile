# apps/{{name}} — Laravel Rust app with its own Cargo workspace.
.PHONY: build test lint fmt dev clean

build: ; cargo build
test:  ; cargo test
lint:  ; cargo fmt --check && cargo clippy --all-targets -- -D warnings
fmt:   ; cargo fmt
dev:   ; cargo run
clean: ; cargo clean

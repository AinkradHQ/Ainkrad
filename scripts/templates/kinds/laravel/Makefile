# apps/{{name}} — Laravel Rust app with its own Cargo workspace.
.PHONY: build test lint fmt dev clean

build: ; cargo build
# FILTER (ak test <part> <filter>): a test file, tests/<FILTER>.rs, or part of a test's name.
test:  ; cargo test $(if $(wildcard tests/$(FILTER).rs),--test $(FILTER),$(FILTER))
lint:  ; cargo fmt --check && cargo clippy --all-targets -- -D warnings
fmt:   ; cargo fmt
dev:   ; cargo run
clean: ; cargo clean

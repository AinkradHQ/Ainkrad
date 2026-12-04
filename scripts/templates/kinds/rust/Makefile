# apps/{{name}} — Rust app. Run targets from the repo root: scripts/run.sh <target> {{name}}
PKG := ainkrad-{{name}}
.PHONY: build test lint fmt dev clean

build: ; cargo build -p $(PKG)
test:  ; cargo test -p $(PKG)
lint:  ; cargo fmt -p $(PKG) --check && cargo clippy -p $(PKG) --all-targets -- -D warnings
fmt:   ; cargo fmt -p $(PKG)
dev:   ; cargo run -p $(PKG)
clean: ; cargo clean -p $(PKG)

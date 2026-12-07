# apps/{{name}} — Rust app. Run targets from the repo root: ak <target> {{name}}
PKG := ainkrad-{{name}}
.PHONY: build test lint fmt dev clean

build: ; cargo build -p $(PKG)
# FILTER (ak test <part> <filter>): a test file, tests/<FILTER>.rs, or part of a test's name.
test:  ; cargo test -p $(PKG) $(if $(wildcard tests/$(FILTER).rs),--test $(FILTER),$(FILTER))
lint:  ; cargo fmt -p $(PKG) --check && cargo clippy -p $(PKG) --all-targets -- -D warnings
fmt:   ; cargo fmt -p $(PKG)
dev:   ; cargo run -p $(PKG)
clean: ; cargo clean -p $(PKG)

# packages/rust/protocol — shared Rust crate ainkrad-protocol.
PKG := ainkrad-protocol
.PHONY: build test lint fmt dev clean

build: ; cargo build -p $(PKG)
# FILTER (ak test <part> <filter>): a test file, tests/<FILTER>.rs, or part of a test's name.
test:  ; cargo test -p $(PKG) $(if $(wildcard tests/$(FILTER).rs),--test $(FILTER),$(FILTER))
lint:  ; cargo fmt -p $(PKG) --check && cargo clippy -p $(PKG) --all-targets -- -D warnings
fmt:   ; cargo fmt -p $(PKG)
dev:   ; @echo "$(PKG) is a library: nothing to run"
clean: ; cargo clean -p $(PKG)

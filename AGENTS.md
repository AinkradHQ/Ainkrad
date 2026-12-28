# Ainkrad — working guide

How to work in this repository, for people and AI agents. Read it before your first change.

## Start here

1. Run `./ak setup` to check this computer is ready and fix what is missing. It also puts `ak` on
   your PATH, so from then on every command is `ak <command>`, from any folder in the repo.
2. Run `ak list` to see which parts exist.
3. Read the part you will change: its folder under `apps/` or `packages/`, and its `Makefile`.

## Layout

| Path | Holds |
|---|---|
| `apps/<name>` | one folder per part that ships: `core` (Laravel Rust server), `cli` (the `ainkrad` binary), `mac` |
| `packages/rust/<name>` | Rust libraries, named `ainkrad-<name>`: shared code, and `runner`, the machine side that `ainkrad machine` fronts |
| `packages/swift/<name>` | shared Swift packages, named `Ainkrad<Name>` |
| `packages/ts/<name>` | shared web packages, named `@ainkrad/<name>` |
| `contracts/` | the API schema — the single source every client follows |
| `config/rust/` | the Cargo workspace (`Cargo.toml`, `Cargo.lock`, build output in `target/`) and `rust-toolchain.toml` |
| `.github/` | CI and release workflows, the release description (`release/`), issue and PR templates, `SECURITY.md` |
| `ak` → `scripts/run.sh` | the one entry point: `./ak setup` once, then `ak` from any folder in the repo; no arguments for help |
| `scripts/commands/` | one file per command: `setup`, `new`, `check`, `ci-matrix`, `release-notes`; `<app>-<command>.sh` adds one to an app (`ak core deploy`) |
| `scripts/lib/common.sh` | shared helpers: messages, prompts, part lookup, templates |
| `scripts/templates/` | `root/`: shared language config; `kinds/<kind>/`: what each new part starts with |

The root holds only `AGENTS.md`, `LICENSE`, `README.md`, `.gitignore`, `.env.example` and `ak`,
plus the language config that `ak new` adds when the first part of a language is created. Don't
add other root files.

## The rule

Apps depend on `packages/` only — never on another app. Packages never depend on an app.
When two apps need the same code, move it to `packages/` and depend on that. A large subsystem
that an app only fronts, like the machine side (`runner`), is a package too, so the binary stays thin.
`ak check` enforces this, and CI runs it on every pull request.

## Where a change goes

| Change | Goes in |
|---|---|
| A feature of one app | that app's folder under `apps/` |
| Code two or more apps need | a package under `packages/<language>/` — create one with `ak new rust-lib <name>` |
| An API endpoint or message | `contracts/` first, then Core, then the clients |
| A new app or service | `ak new <kind> <name>` — never create the folder by hand |
| A repo command or helper | `scripts/commands/` and `scripts/lib/common.sh`, listed in `ak` help |
| What new parts start with | `scripts/templates/kinds/<kind>/` |

## Commands

| Command | Does |
|---|---|
| `ak setup [--check]` | check this computer is ready (tools, pinned Rust, settings, Postgres) and offer to fix what is missing |
| `ak new [kind] [name]` | add a part — guided when arguments are left out |
| `ak list` | every part and its kind |
| `ak dev [app]` | run an app; with none, Core and a machine paired to it (state in `.dev/`) |
| `ak <app> [command]` | run an app's own command, e.g. `ak core migrate`; without one, list them |
| `ak help` | every command, with examples (also `-h`, `--help`) |
| `ak build\|test\|lint\|fmt\|clean [part]` | one part (by name or path), or every part |
| `ak test <part> <filter>` | one test file (`tests/<filter>.rs`) or the tests whose name contains it |
| `ak check` | the dependency rule |
| `ak e2e` | the M1 acceptance list end to end: a throwaway Core, CLI and machine (fake agent); needs Docker |
| `ak core deploy <ssh-host>` | put the last commit's Core on a Linux server: `--domain <name>` installs it, without it updates |
| `ak core package [arch]` | only build that package for Linux (`arm64`, `x64`), in Docker |
| `ak e2e-install` | Core's install, update, uninstall and restore on a throwaway server (systemd in Docker) |
| `ak db` | start the dev Postgres (Docker) |
| `ak release-notes <tag>` | a release's description from `.github/release/` (`--changes`: only what's new) |
| `ak env [part]` | write each app's `.env` from the root `.env` |

Kinds: `rust` · `laravel` · `swift` · `web` (apps) and `rust-lib` · `swift-lib` · `ts-lib` (packages).
Every part has its own `Makefile` with `build test lint fmt dev clean`; `ak` calls it.

## How to make a change

1. Branch from `development`: `<type>/<slug>`, for example `feat/runner-queue` or `fix/mac-login`.
2. Make the change in the right place (see above). Add or update tests for new behaviour.
3. Run `ak lint <part>` and `ak test <part>` for every part you touched,
   and `ak check` if you changed dependencies.
4. Commit with Conventional Commits and the part as scope: `feat(core): add sign-in`,
   `fix(mac): keep the window size`, `chore(scripts): …`. Use `!` for breaking changes.
5. Open a pull request against `development` and fill in the template. Merges use merge commits —
   never squash or rebase. `main` holds releases.

## Settings

One root `.env` (git-ignored) holds every setting of every app. `.env.example` beside it lists
them all, with comments, and `ak` creates `.env` from it on first use, with a fresh
`APP_KEY`. An app that takes settings has its own `.env.example`, which lists the keys it reads.
Before every part command, `ak` writes that app's `.env` from the root one. Edit the
root `.env` only, because app `.env` files are overwritten. A new setting goes in the app's
`.env.example` and in the root `.env.example`.

## Done means

- `lint` and `test` pass for every part you touched, and `check` passes.
- New behaviour has tests.
- UI changes were run and screenshotted, in light and dark.
- No secrets, keys or `.env` files are committed.

## Conventions

- **Each language uses its own tools.** One Cargo workspace for Rust apps and crates, in
  `config/rust/`: each member names it with `workspace = "…/config/rust"` in its `[package]`, and
  `ak new` adds both. Run Rust through `ak`, which applies the pinned toolchain
  (`config/rust/rust-toolchain.toml`) as `RUSTUP_TOOLCHAIN`; plain `cargo` outside `ak` uses your
  default Rust. Laravel Rust apps keep their own workspace. Swift uses Swift
  Package Manager, and apps use XcodeGen. Web code uses one pnpm workspace.
- **Rust:** edition 2024, `unsafe_code` forbidden, clippy warnings fail lint.
- **Swift:** Swift 6 with complete strict concurrency, macOS 14 and later, formatted by
  `swift format` with the root `.swift-format`.
- **Generated files stay out of git.** Edit `project.yml`, never the `.xcodeproj`.
- **Language config is created once.** After `new` copies `config/rust/Cargo.toml`,
  `config/rust/rust-toolchain.toml`, `pnpm-workspace.yaml` or `.swift-format` into the repo, edit
  that copy. The template only seeds the first one.

## Core (Laravel Rust)

`apps/core` is an API-only Laravel for Rust server: no frontend, no Node.

- **Read the framework's docs, matched to the pinned version, before writing Core code.** They
  ship inside the crate: `ls ~/.cargo/registry/src/*/laravel-rust-0.2.0/docs` (after a first
  build). Never guess its APIs from Laravel PHP or other Rust frameworks.
- Layout: `src/app.rs` (migrations, routing), `src/routes/api.rs` (every route, under `/api`),
  `src/http/handlers/` (one module per resource), `src/http/middleware/`, `src/models/`,
  `src/config/`, `src/console/`, `src/events/` and `src/listeners/`, `database/migrations/`,
  `tests/`.
- Handlers stay thin and resource-shaped (`index`, `show`, `store`, `update`, `destroy`); the
  logic goes in a plain module they call. Wire types come from `packages/rust/protocol`.
- Tests are HTTP feature tests with `#[laravel::test]`; each gets its own database. Start
  Postgres first with `ak db`.
- `laravel-rust` is pinned exactly. Upgrade on purpose, one version at a time, reading its
  `UPGRADE.md`.

## CI

`.github/workflows/ci.yml` runs shellcheck and the dependency rule, then `lint` and `test` for each
part whose files changed: the Swift parts together on the owner's Mac (a self-hosted runner,
label `ainkrad-mac`), the rest on Linux. When Core, the CLI or a Rust package changed, it also runs
`ak e2e`. `cargo deny` checks the Rust dependencies for advisories, licences and sources
(`.github/deny.toml`). A change outside `apps/` checks every part. The **CI result** check sums
them up, and branch protection requires it.

## Releases

Releasing is the owner's call: push a `v*` tag matching the version in `config/rust/Cargo.toml`
and `apps/core/Cargo.toml`. `.github/workflows/release.yml` then:

1. builds `ainkrad-<os>-<arch>.tar.gz` for Linux and macOS (arm64, x64) and opens the release as a
   **draft**, its description from `.github/release/` (preview it with `ak release-notes <tag>`);
2. on the owner's Mac, builds the Mac app, signs it with the owner's "Ainkrad Code Signing"
   certificate, and adds `Ainkrad-macos-arm64.dmg` (to install), `Ainkrad-macos-arm64.zip` and
   `appcast.xml` (Sparkle's updates);
3. signs `latest.json` with the release key (`~/.config/ainkrad-release/update.key`, never in the
   repo) and only then **publishes** the release.

Until that last step, Cores, machines, the Mac app and the one-line install keep reading the
release before. Core, machines and the Mac app then update themselves: each checks
`latest.json.sig` against the key built into `packages/rust/update` before installing. A pull
request that changes the workflow runs the build without publishing.

The owner's Mac runner must run inside the logged-in session (no `SessionCreate` in its
LaunchAgent), or `codesign` can't reach the certificate's key (`errSecInternalComponent`).

## Don't

- Don't depend on another app, even for "just one type". Move it to `packages/`.
- Don't create part folders by hand. Use `ak new` so the Makefile, CI and root config
  line up.
- Don't add files to the repository root.
- Don't commit generated output: `target/`, `.build/`, `node_modules/`, `*.xcodeproj`, `dist/`.
- Don't commit secrets. They go in the root `.env`, which git ignores.

# Ainkrad

**Your AI. Always on.** The agentic platform for software engineers.

Ainkrad runs your AI coding sessions (Claude Code, Codex, Gemini CLI, OpenCode) on machines you
choose, and lets you follow and steer them from your Mac or the terminal. Your agents keep working
when you step away, and ask you only when they need you.

## What it does

- **Runs sessions on your machines.** Your servers and laptops do the work, close to your code. Core
  picks a free machine for each AI Session.
- **Keeps you in the loop.** Every step, plan, change and question as it happens; you answer from
  the Mac app or the terminal.
- **Organises the work.** Projects from your GitHub repos, terminals on your machines, SSH hosts,
  and Lore, the notes you and your agents share.
- **Stays yours.** You host Core yourself. Your work, accounts and keys stay with you.
- **Updates itself.** Core, your machines and the Mac app install new releases at a quiet moment,
  each checked against Ainkrad's release key first.

## Get it

Every [release](https://github.com/AinkradHQ/Ainkrad/releases/latest) has these:

| Part | How |
|---|---|
| **Core**, on your Linux server | `curl -fsSL https://ainkrad.io/install \| sh`: it installs Core, asks for its domain and ends with a pair code. |
| **Mac app** (Apple silicon) | Download `Ainkrad-macos-arm64.dmg`, open it and drag Ainkrad to Applications. Pair it with Core's code. |
| **A machine** (Linux or Mac) | In the Mac app, **Machines → Add Machine…**, then run the one line it shows on that computer. |

The Mac app is signed with Ainkrad's own certificate, not an Apple Developer ID. If macOS won't
open it the first time, open **System Settings → Privacy & Security** and click **Open Anyway**.

## Status

Early, and in daily use by its author. Expect rough edges and breaking changes between releases.

| Part | What it is | Built with | Status |
|---|---|---|---|
| Core | The server every client and machine talks to | [Laravel Rust](https://laravel.com/rust) | Released |
| CLI | `ainkrad`: Core's install, a machine, and Ainkrad from the terminal | Rust | Released |
| Mac | The desktop app | SwiftUI | Released |
| Mobile, Windows, Web | Apps for every other screen | — | Later |

## How it fits together

```mermaid
flowchart LR
    mac["Mac app"] -->|API + live events| core["Core"]
    cli["CLI"] -->|API| core
    core <-->|link| machines["Machines"]
    machines --> agents["Claude Code · Codex · Gemini CLI · OpenCode"]
```

**Core** is the server every client talks to: it keeps the projects, sessions and accounts, and
hands each AI Session to a machine. **Machines** (the `ainkrad` command running as a service) keep a
link to Core and run the agents. The API is defined once, in `contracts/`, and every client follows
it.

## Repository layout

```
apps/        every part that ships: core, cli, mac
packages/    code shared between apps: rust (runner, protocol, update…), swift (kit, ui), ts
contracts/   the API schema
config/      the Rust workspace and toolchain
scripts/     setup, scaffolding and the ak commands
```

Apps share code only through `packages/`, never by depending on each other.

## Building from source

You need macOS or Linux, and only the tools for the parts you work on. `setup` tells you which
ones are missing and offers to install them.

```sh
git clone https://github.com/AinkradHQ/Ainkrad.git
cd Ainkrad
./ak setup                  # first time: check this computer, fix what is missing, put ak on your PATH
ak list                     # see the parts
ak test                     # test every part
ak dev                      # run Core on http://127.0.0.1:7420 with a machine paired to it
ak dev mac                  # run the Mac app
ak                          # every command
```

## Contributing

Ideas and bug reports are welcome in [issues](https://github.com/AinkradHQ/Ainkrad/issues). For
code, branch from `development`, keep each pull request to one change, and make sure
`ak lint <part>` and `ak test <part>` pass. Commits follow
[Conventional Commits](https://www.conventionalcommits.org), with the part as the scope:
`feat(core): add sign-in`.

[`AGENTS.md`](AGENTS.md) is the full working guide, for people and AI agents alike.

## Security

Please report vulnerabilities privately, as described in [`SECURITY.md`](.github/SECURITY.md),
never in a public issue.

## License

Ainkrad is source-available, not open source. You may read the code, build it, run it for your
own use and contribute to it. You may not redistribute it, offer it as a service, or use it to
build a competing product. The full terms are in [`LICENSE`](LICENSE).

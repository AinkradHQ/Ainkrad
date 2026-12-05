# Ainkrad

The agentic platform for software engineers.

Ainkrad runs your AI coding sessions — Claude Code, Codex, OpenCode and others — on machines you
choose, and lets you follow and steer them from anywhere: your Mac, your phone, the web or the
terminal. Your agents keep working when you step away, and ask you only when they need you.

## What it does

- **Runs sessions on your machines.** Runners on your servers or laptops do the work, close to your code.
- **Keeps you in the loop.** See plans, changes and questions as they happen. Approve from any device.
- **Remembers.** Projects, decisions and context carry across sessions, so you explain things once.
- **Stays yours.** You host Core yourself. Your work, accounts and keys stay with you.

## Status

Ainkrad is being rebuilt in this repository as one platform. It is early: there is nothing to
install yet. Follow along at [ainkrad.io](https://ainkrad.io).

| Part | What it is | Built with | Status |
|---|---|---|---|
| Core | The server every client talks to | [Laravel Rust](https://laravel.com/rust) | Planned |
| Runner | Runs AI sessions on your machines | Rust | Planned |
| CLI | Ainkrad from the terminal | Rust | Planned |
| Mac | The desktop app | SwiftUI | Planned |
| Mobile, Windows, Web | Apps for every other screen | — | Later |

## How it fits together

```mermaid
flowchart LR
    clients["Mac · Mobile · Windows · Web · CLI"] -->|API| core["Core"]
    core -->|jobs| runners["Runners"]
```

**Core** is the server every client talks to. **Runners** take jobs from Core and run them on your
machines. The API is defined once, in `contracts/`, and every client follows it.

## Repository layout

```
apps/        every part that ships: core, runner, cli, mac
packages/    code shared between apps: rust, swift, ts
contracts/   the API schema
scripts/     setup, scaffolding and the commands below
```

Apps share code only through `packages/` — never by depending on each other.

## Building from source

You need macOS or Linux, and only the tools for the parts you work on. `setup` tells you which
ones are missing and offers to install them.

```sh
git clone https://github.com/AinkradHQ/Ainkrad.git
cd Ainkrad
./ak setup                  # first time: check this computer, fix what is missing, put ak on your PATH
ak list                     # see the parts
ak test                     # test every part
ak dev core                 # run Core on http://127.0.0.1:7420
ak core migrate             # run one of Core's own commands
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

Please report vulnerabilities privately, as described in [`SECURITY.md`](.github/SECURITY.md) —
never in a public issue.

## License

Ainkrad is source-available, not open source. You may read the code, build it, run it for your
own use and contribute to it. You may not redistribute it, offer it as a service, or use it to
build a competing product. The full terms are in [`LICENSE`](LICENSE).

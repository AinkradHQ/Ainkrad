# Security policy

## Reporting a vulnerability

Please report security issues privately through
[GitHub security advisories](https://github.com/AinkradHQ/Ainkrad/security/advisories/new).
Do not open a public issue.

Include what you found, how to reproduce it, and the impact you expect. You will get a reply
within a few days, and we will keep you updated until it is fixed. Once a fix is released, we are
happy to credit you in the advisory.

Test only against a Core and machines you run yourself, never against someone else's.

## Supported versions

Ainkrad is in early development. Only the latest release receives security fixes; Core, machines
and the Mac app update themselves to it.

## Scope

Everything in this repository and its releases:

- **Core**: its API, live events, pairing and device tokens, and the accounts it keeps.
- **Machines**: the link to Core, and the AI Sessions and terminals they run.
- **The Mac app** and the **CLI**.
- **Install and updates**: `install.sh`, the one-line machine join, Core's root update service,
  and the release pipeline.

## How releases are verified

- Every release carries `latest.json`, listing each file's SHA-256, and `latest.json.sig`, an
  ed25519 signature over it. Core, machines and the Mac app check the signature against the
  release key built into Ainkrad, then each download against its listed hash, before they install
  anything. The private key never leaves the owner's Mac.
- The Mac app's updates come through Sparkle, signed with the same key (`appcast.xml`).
- The Mac app is code-signed with Ainkrad's own certificate (not an Apple Developer ID), the same
  one every release, so macOS keeps its permissions across updates.
- `SHA256SUMS` lists every file, and `install.sh` checks each download against it.

A report that any of these checks can be skipped or fooled is in scope and welcome.

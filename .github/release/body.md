<p align="center"><img src="https://raw.githubusercontent.com/{{REPO}}/{{TAG}}/.github/release/icon.png" width="128" alt="Ainkrad"></p>

<h1 align="center">Ainkrad {{VERSION}}</h1>

<p align="center"><b>Your AI. Always on.</b><br>AI coding sessions on your own machines: Core runs them, and the Mac app shows each step and asks you when they need you.</p>

## What's new

{{CHANGES}}

## Get it

| | How |
|---|---|
| **Mac app**<br>Apple silicon | Download **[Ainkrad-macos-arm64.dmg](https://github.com/{{REPO}}/releases/download/{{TAG}}/Ainkrad-macos-arm64.dmg)**, open it and drag Ainkrad to Applications. |
| **Core**<br>your Linux server | `curl -fsSL https://ainkrad.io/install \| sh`<br>It installs Core and ends with a pair code for the Mac app. |
| **A machine**<br>Linux or Mac | In the Mac app, **Machines → Add Machine…**, then run the one line it shows on that computer. |

## Already on Ainkrad?

Nothing to do. Core, your machines and the Mac app update themselves at a quiet moment, when no AI Session is working. **Settings → General → Updates** shows where each one is.

<details>
<summary><b>Files and checks</b></summary>

| File | What it is |
|---|---|
| `Ainkrad-macos-arm64.dmg` | the Mac app, to install |
| `Ainkrad-macos-arm64.zip` | the Mac app, for its own updates |
| `ainkrad-linux-x64.tar.gz`, `ainkrad-linux-arm64.tar.gz` | Core and the `ainkrad` command for Linux |
| `ainkrad-macos-arm64.tar.gz`, `ainkrad-macos-x64.tar.gz` | the `ainkrad` command for a Mac |
| `install.sh` | the one-line install |
| `SHA256SUMS` | every file's SHA-256 |
| `latest.json`, `latest.json.sig` | the release manifest, signed with Ainkrad's release key: every part checks it before it updates |
| `appcast.xml` | the Mac app's update feed |

The Mac app is signed with Ainkrad's own certificate rather than an Apple Developer ID. If macOS won't open it the first time, open **System Settings → Privacy & Security** and click **Open Anyway**.

</details>

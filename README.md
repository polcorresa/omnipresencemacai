<img src="assets/icon.svg" width="64" height="64" alt="">

# OmniPresenceMacAI

**OmniPresence** is a personal, always-available AI launcher for the macOS menu bar. Press a hotkey anywhere, ask a question (optionally about a screenshot), and get the answer silently on the clipboard or in a floating panel. The AI is whatever CLI is on your PATH (Claude Code by default). See [SPEC.md](SPEC.md).

## Requirements

- Apple Silicon Mac, macOS 15 or later
- Xcode or the Command Line Tools (Swift 6)
- The `claude` CLI installed and logged in (`claude` works in your terminal)
- Recommended: a free **Apple Development** signing certificate (see [Signing](#signing))

## Install

```sh
make install
```

This builds a release `.app`, signs it, copies it to `~/Applications/OmniPresence.app` (replacing any older copy) and launches it. It lives only in the menu bar, with no Dock icon. Install it this way rather than running from `build/`: launch at login (`SMAppService`) works best when the app stays in one stable location.

| Command | What it does |
|---|---|
| `make build` | `swift build -c release --arch arm64`, assemble and sign `build/OmniPresence.app` |
| `make run` | build, quit any running instance, open `build/OmniPresence.app` |
| `make install` | build, install to `~/Applications`, open it |
| `make test` | `swift test` |
| `make icon` | regenerate `Resources/AppIcon.icns` from `assets/icon.svg` (the result is committed) |
| `make logs` | open `~/Library/Logs/OmniPresence` |
| `make clean` | remove `build/` and `.build/` |

## Usage

| Hotkey | Default |
|---|---|
| Ask | `⌥Space` |
| Capture & ask | `⌥⇧Space` |

Both can be changed in Settings.

- Config: `~/.config/omnipresence/config.json` (reloaded live when it changes)
- Logs: `~/Library/Logs/OmniPresence/` (one JSONL file per day, kept for 14 days)

## Permissions

- **Screen Recording**: only needed for Capture & ask. macOS asks the first time you capture.
- No Accessibility permission is needed.

## Signing

macOS ties the Screen Recording permission to the app's code signature. The build picks an identity in this order:

1. `SIGN_IDENTITY`, if set: `make install SIGN_IDENTITY="Apple Development: you@example.com (TEAMID)"`
2. The first `Apple Development:` identity from `security find-identity -v -p codesigning`
3. Ad-hoc (`-`), with a loud warning. An ad-hoc signature changes on every build, so **macOS forgets the Screen Recording permission after every rebuild**.

To get a free Apple Development certificate: open Xcode → Settings → Accounts, add your Apple ID, select your Personal Team → Manage Certificates… → **+** → Apple Development. Then rebuild.

Created in [T3 Code](https://t3.codes).

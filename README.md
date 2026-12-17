<img src="assets/icon.svg" width="64" height="64" alt="">

# OmniPresenceMacAI

**OmniPresence** is a personal, always-available AI launcher for the macOS menu bar. Press a hotkey anywhere, ask a question (optionally about a screenshot or the text you have selected), and get the answer silently on the clipboard, in a floating panel, or pasted over your selection. The AI is whatever CLI is on your PATH: Claude Code (default), Codex, or any command you configure. See [SPEC.md](SPEC.md).

## Requirements

- Apple Silicon Mac, macOS 15 or later
- Xcode or the Command Line Tools (Swift 6)
- At least one AI CLI installed and logged in: `claude` (default), `codex` or `agy` (Antigravity). Or any other CLI, through a custom command (see [Providers](#providers))
- Recommended: a free **Apple Development** signing certificate (see [Signing](#signing))

## Install

```sh
make install
```

This builds a release `.app`, signs it, copies it to `~/Applications/OmniPresence.app` (replacing any older copy) and launches it. It lives only in the menu bar (a solid rounded square that dims while a request is running), with no Dock icon. Install it this way rather than running from `build/`: launch at login (`SMAppService`) works best when the app stays in one stable location.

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
| Ask about selected text | `⌥⇧T` |

All three can be changed in Settings.

- **Ask**: opens the prompt bar. `Enter` sends the question, `⌘Enter` sends it with the other output mode (clipboard ↔ panel), `Esc` closes the bar.
- **Capture & ask**: takes a screenshot. By default it sends it straight away with the capture prompt (`captureAutoSubmit`). Turn that off to type your own question first.
- **Ask about selected text**: sends the selected text with the selection prompt and, by default, pastes the answer over the selection. Your clipboard is restored afterwards. If you've switched to another app by the time the answer arrives, it goes to the clipboard instead.

- Config: `~/.config/omnipresence/config.json` (reloaded live when it changes)
- Logs: `~/Library/Logs/OmniPresence/` (one JSONL file per day, kept for 14 days)

## Providers

Pick the provider and its model in Settings. Each provider remembers its own model.

| Provider | Runs |
|---|---|
| `claude` | Claude Code (`claude`) |
| `codex` | `codex exec` in a read-only sandbox |
| `agy` | Antigravity (`agy --print`), read-only: file edits and shell commands are blocked |
| `custom` | the `customCommand` template from the config |

A custom command is a template with the placeholders `{prompt}`, `{image}`, `{model}` and `{system}`, for example:

```
llm -m {model} --system {system} {prompt}
```

- It is split into arguments like a shell command would be, but it is **never run through a shell**: no pipes, `$VAR` or globbing.
- Without `{prompt}`, the prompt is sent on stdin.
- When there's no screenshot, `{image}` and the option right before it (e.g. `--image {image}`) are left out.
- Unlike the built-in providers, a custom command runs with no sandbox.

## Permissions

- **Screen Recording**: only needed for Capture & ask. macOS asks the first time you capture.
- **Accessibility**: only needed for Ask about selected text, to read the selection and paste the answer. Grant it from the menu bar menu (**Grant Accessibility…**) or in System Settings › Privacy & Security › Accessibility.

## Signing

macOS ties the Screen Recording permission to the app's code signature. The build picks an identity in this order:

1. `SIGN_IDENTITY`, if set: `make install SIGN_IDENTITY="Apple Development: you@example.com (TEAMID)"`
2. The first `Apple Development:` identity from `security find-identity -v -p codesigning`
3. Ad-hoc (`-`), with a loud warning. An ad-hoc signature normally changes on every build, which would make macOS forget the permission. To avoid that, the build pins the ad-hoc signature's designated requirement to the bundle id (`com.omnipresence.mac`), so permissions usually survive rebuilds. A real certificate is still the more reliable option.

To get a free Apple Development certificate: open Xcode → Settings → Accounts, add your Apple ID, select your Personal Team → Manage Certificates… → **+** → Apple Development. Then rebuild.

Created in [T3 Code](https://t3.codes).

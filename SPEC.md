# OmniPresence — Spec v1

A personal, always-available AI launcher for macOS. Press a hotkey anywhere, ask a question (optionally about a screenshot), and get the answer silently on the clipboard or in a floating panel. The AI is whatever CLI is installed on the PATH.

## Scope

| | |
|---|---|
| Audience | Personal use only (no notarization, no App Store) |
| Platform | macOS 15+, Apple Silicon (arm64) only |
| Stack | Swift 6, SwiftUI + AppKit, Swift Package Manager + `Makefile` |
| App type | Menu bar only (`LSUIElement`), no Dock icon, launch at login via `SMAppService` |
| Dependencies | [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts), [MarkdownUI](https://github.com/gonzalezreal/swift-markdown-ui) |
| Signing | "Apple Development" certificate (free Apple ID) so the Screen Recording permission survives rebuilds; never ad-hoc |

## 1. Triggers

Two global hotkeys, both configurable in the settings window:

| Hotkey | Default | Behavior |
|---|---|---|
| Ask | `⌥Space` | Opens the prompt bar (text only) |
| Capture & ask | `⌥⇧Space` | Starts the native crosshair (`screencapture -i`, Space toggles window mode). After the capture, the prompt bar opens with the image attached. Esc cancels everything |

**Prompt bar**
- A non-activating floating `NSPanel` that doesn't steal focus from the app you're in, shown centered on the screen that contains the mouse cursor.
- It has a text field, a thumbnail of the attached screenshot (removable with ✕), and a 📷 button that adds a capture from the text-only bar.
- `Enter` submits using the default output mode. `⌘Enter` submits using the other mode.
- `Esc` closes the bar without sending.

## 2. Providers

- At launch, the app gets the user's real PATH from the login shell (`zsh -lic 'echo $PATH'`), because GUI apps don't inherit it.
- It scans for known CLIs. If exactly one is found, that one is used. If several are found, the default is picked in settings.
- Every provider sits behind one shared adapter interface: `run(prompt, imagePath?, outputMode) -> Result<String, ProviderError>`.
- **v1 ships one adapter: Claude Code** (`claude`, the only CLI found on this machine). Codex, Gemini and Ollama adapters come later.

### Claude Code invocation

```
cd ~ && claude -p "<prompt>" \
  --model <setting, default: sonnet> \
  --no-session-persistence \
  --strict-mcp-config \
  --tools Read Glob Grep Bash WebSearch \
  --allowedTools Read Glob Grep WebSearch "Bash(mdfind:*)" "Bash(textutil -convert txt -stdout:*)" \
  --disallowedTools Edit Write NotebookEdit WebFetch \
                    "Read(~/.ssh/**)" "Read(~/.aws/**)" "Read(~/.gnupg/**)" "Read(~/Library/Keychains/**)" \
  --append-system-prompt "<system prompt>"
```

- **Answer-only, with read access to your files.** It can read, search and convert documents. It cannot edit, write, delete, or run any shell command except `mdfind` and `textutil -convert txt -stdout`.
- **Web search is on, web fetch is off.** That blocks the main way a malicious screenshot or document could send your files to a URL.
- **No MCP servers** (`--strict-mcp-config`), for speed and so connector tools can't add actions. Your global `CLAUDE.md` is still loaded.
- A screenshot is passed as a file path in the prompt (`[Attached screenshot: /path.png]`), which Claude opens with `Read`.
- **To verify in milestone 1:** permission `allow` rules in `~/.claude/settings.json` must not be able to widen the Bash allowlist. If they can, add `--setting-sources` to exclude them.

### System prompt (editable in settings)

> You are a desktop assistant. Reply with only the answer: no preamble, no closing remarks. Match the user's language. You may read files on this Mac to answer; you cannot modify anything.

In clipboard mode, this line is appended: *"Output plain text, no Markdown."*

## 3. Output

Default mode set in settings, with a per-request override (`⌘Enter`).

| Mode | Behavior |
|---|---|
| Clipboard | The answer is written to `NSPasteboard`. A subtle sound plays on completion (can be turned off) |
| Dialog | When the complete answer is ready, a floating panel opens near the top of the active screen. It renders Markdown with MarkdownUI, has a Copy button, closes on `Esc`, and stays open when you click elsewhere. One question, one answer (follow-ups are v2) |

### Silence rules

- **While a request runs:** no window, spinner or sound. The bar disappears as soon as you press Enter.
- **Indicator:** the menu bar icon dims while a request runs. That's the only sign.
- **Errors always show:** a small panel in the dialog position with a human-readable cause (CLI not found, not logged in, timeout, non-zero exit plus stderr summary).
- **Timeout:** 3 min (configurable). The process is then killed and an error shown.
- **Concurrency:** one request at a time. A new request kills the pending process and replaces it.

## 4. Menu bar

- Last answer (reopens it in the dialog)
- Stop current request (only while one is running)
- Settings…
- Open logs
- Permissions status (shows a warning if Screen Recording is missing)
- Quit

## 5. Settings

- Stored in **`~/.config/omnipresence/config.json`**. The app watches the file and reloads it live when it changes.
- A small SwiftUI settings window covers the main fields, including the two hotkey recorders. Hotkeys are stored by KeyboardShortcuts in `UserDefaults`; everything else lives in the JSON file.

```json
{
  "provider": "claude",
  "model": "sonnet",
  "defaultOutput": "clipboard",
  "completionSound": true,
  "timeoutSeconds": 180,
  "systemPrompt": "…",
  "launchAtLogin": true
}
```

## 6. Data handling

| Data | Where | Retention |
|---|---|---|
| Screenshots | `~/Library/Caches/OmniPresence/` | Deleted when the request finishes (success, error or cancel) |
| Logs | `~/Library/Logs/OmniPresence/YYYY-MM-DD.jsonl` (time, provider, model, prompt, duration, exit code, output) | Auto-deleted after 14 days. Screenshots are never stored in logs |
| Last answer | In memory | Until the app quits |

## 7. Permissions and first run

- **Screen Recording:** needed only for capture. On the first capture, the app checks `CGPreflightScreenCaptureAccess()`, requests access if missing, and shows a menu item that opens the right System Settings pane.
- No Accessibility permission is needed: the hotkeys use Carbon `RegisterEventHotKey` via KeyboardShortcuts, and the app never reads or types into other apps.
- First launch: the app finds the CLI on PATH, writes a default `config.json`, and shows a one-time notice: "OmniPresence is running — ⌥Space to ask".

## 8. Milestones

1. **Skeleton:** SPM project, `Makefile` (build → `.app` bundle → sign → run), menu bar icon, login-shell PATH lookup, Claude adapter run from a debug menu item. Verify the tool restrictions.
2. **Ask flow:** text hotkey → prompt bar → silent run → clipboard and sound, plus the error panel.
3. **Dialog output:** floating Markdown panel, `⌘Enter` override, "Last answer".
4. **Capture flow:** second hotkey, `screencapture -i`, thumbnail, Screen Recording handling, temp cleanup.
5. **Settings:** JSON config with live reload, settings window with hotkey recorders, launch at login, logs with 14-day rotation.

## Out of scope for v1

Follow-up conversations, a history browser, providers other than Claude, streaming output, agent actions (write/execute), distribution and notarization.

# ClaudeBar

Live [Claude Code](https://claude.com/claude-code) status on the MacBook Pro Touch Bar.

ClaudeBar puts a small Clawd icon in the Touch Bar Control Strip. Tap it to see what Claude is doing right now, how much of your plan you have used, and to approve or deny permission prompts without switching back to the terminal.

![Working](docs/images/2-working-sonnet.png)
![Permission prompt](docs/images/3-needs-you-haiku.png)
![Details](docs/images/6-details.png)

## Features

- **Live session status**: Ready, Working (with the current tool and elapsed time), Needs you, Done and Error.
- **Permission prompts on the Touch Bar**: tap **Deny**, or press and hold **Allow**. The bar takes over automatically and plays a sound when Claude needs you.
- **Plan usage**: 5-hour and weekly meters, plus per-model weekly limits, with reset times.
- **Details view**: model and effort, context window use, usage and project.
- **Multiple sessions**: every running Claude Code session is listed, and you choose which one the bar follows.
- **Menu bar item**: a small menu to see all sessions, refresh usage, re-add the Touch Bar icon or quit.
- **Starts at login** and restarts itself if it crashes.

## Requirements

| Requirement | Notes |
|---|---|
| MacBook Pro with a Touch Bar | ClaudeBar has nothing to show on Macs without one. |
| macOS 13 Ventura or later | |
| Xcode Command Line Tools | Provides `swift` to build the app: `xcode-select --install` |
| `jq` | Used by the installer and the hook: `brew install jq` |
| Claude Code | Logged in with a Claude subscription, so the usage meters can be read. |

Optional:

- Herdr to answer permission prompts by sending keys to the right terminal pane.
- [Warp](https://www.warp.dev) to focus the terminal from the Touch Bar.

## Installation

```bash
git clone https://github.com/Kavin-Venkatesh/claude-touchbar.git
cd claude-touchbar
./install.sh
```

Then restart any Claude Code sessions that were already open, so they pick up the new hooks. Tap the Clawd icon in the Control Strip to open the bar.

### What the installer does

1. Builds a release binary with `swift build -c release`.
2. Installs it as `~/Applications/ClaudeBar.app` (a background app with no Dock icon) and signs it ad hoc.
3. Copies the hook to `~/.claude/claudebar/claudebar-hook.sh`.
4. Adds hook entries to `~/.claude/settings.json`, after saving a backup next to it as `settings.json.bak-claudebar-<timestamp>`. Existing hooks are kept.
5. Registers a LaunchAgent (`~/Library/LaunchAgents/dev.local.claudebar.plist`) so the app starts at login and restarts after a crash.

### Installer options

| Command | Effect |
|---|---|
| `./install.sh` | Build, install the app and hooks, start at login |
| `./install.sh --no-hooks` | Same, but leave `~/.claude/settings.json` unchanged |
| `./install.sh --uninstall` | Remove the app, the LaunchAgent and the hooks (a settings backup is kept) |

To update, pull the latest code and run `./install.sh` again.

## Usage

### Opening the bar

Tap the **Clawd** icon in the Control Strip. The coloured dot on the icon shows the state of the current session even while the bar is closed:

| Dot | Meaning |
|---|---|
| Orange | Working |
| Gold | Needs you (permission or input) |
| Green | Done |
| Red | Error |
| Grey | Ready / idle |

### Views

| View | How to open | Shows |
|---|---|---|
| Main | Tap the Clawd icon in the Control Strip | Status, current tool, elapsed time, plan meter |
| Details | Tap the main view | Model, context, 5-hour and weekly usage, project |
| Usage | Tap Context or a usage column in Details | Every limit with its reset time |
| Sessions | Press and hold Clawd, or tap the `+N` badge | One button per running session |

Details, Usage and Sessions close by themselves after 15 seconds.

### Permission prompts

When Claude asks for permission, the bar opens on its own with **Deny** and **Allow**. Allow needs a press and hold, so it cannot be triggered by accident.

How the answer reaches Claude Code depends on where the session runs:

| Session runs in | How it works |
|---|---|
| Herdr | The normal terminal dialog stays open; ClaudeBar answers it by sending keys to the Herdr pane. |
| Any other terminal | The hook waits for your answer from the Touch Bar. If you do not answer within 25 seconds, the normal terminal dialog appears instead. |

Change the wait with the `CLAUDEBAR_PERMISSION_TIMEOUT` environment variable (seconds).

### Multiple sessions

ClaudeBar shows the session that most needs attention: a permission prompt first, then a question, an error, a running session, and finally the most recent one. To follow a specific session, open the Sessions view and tap it. Only sessions that are still running are listed; a session disappears when you exit it or close its terminal.

## How it works

```
Claude Code ──hook events──▶ claudebar-hook.sh ──writes──▶ ~/.claude/claudebar/sessions/<id>.json
                                     ▲                                  │
                                     │ answer file                      │ watches
                                     │ (~/.claude/claudebar/responses)  ▼
                                     └────────────────────────────── ClaudeBar.app ──▶ Touch Bar
```

- **Hook** (`hooks/claudebar-hook.sh`): Claude Code runs it on session, prompt, tool, permission, stop and compact events. It writes one small JSON file per session.
- **App** (`Sources/ClaudeBar`): watches that folder, drops sessions whose process has exited, and draws the Touch Bar. Model and context size come from the session transcript.
- **Usage**: every 3 minutes the app reads the Claude Code login from the macOS Keychain (read only, never refreshed) and asks `api.anthropic.com` for your plan usage. Nothing else leaves your Mac.

The Control Strip icon relies on private macOS Touch Bar APIs, the same ones used by Pock and MTMR. They are looked up at runtime, so if a future macOS removes them the feature switches off instead of crashing.

## Troubleshooting

| Problem | Fix |
|---|---|
| The Clawd icon is missing from the Control Strip | Wait up to 10 seconds; ClaudeBar re-adds it automatically. Otherwise use **Re-add Touch Bar Icon** in the menu bar item. |
| A session does not appear | Restart that Claude Code session so it loads the hooks. Check that `~/.claude/settings.json` contains `claudebar-hook.sh` entries. |
| Usage shows `Not logged in` or `Token expired` | Run `claude` and use it once; Claude Code renews its own login. |
| The app is not running | `launchctl kickstart -k gui/$(id -u)/dev.local.claudebar` |
| Typing into Warp does nothing | Allow ClaudeBar under **System Settings → Privacy & Security → Accessibility**. |

Hook events are logged to `~/.claude/claudebar/events.log` (last ~200 lines).

## Development

```bash
swift build                                   # debug build
swift build -c release                        # release build
.build/release/ClaudeBar --render docs/images # draw every bar state to PNGs, no Touch Bar needed
```

After rebuilding, run `./install.sh` to install and restart the app.

### Project layout

```
Sources/ClaudeBar/
  main.swift                App delegate, menu bar item, wake and unlock handling
  TouchBarController.swift  Touch Bar modes, updates and actions
  Views.swift               Custom Touch Bar views and buttons
  Clawd.swift               Pixel-art Clawd and its moods
  SessionStore.swift        Reads and watches session files
  Session.swift             Session model and paths
  UsageFetcher.swift        Plan usage from the Anthropic API
  Actions.swift             Answers prompts, Herdr and Warp integration
  PrivateTouchBar.swift     Private Control Strip APIs
  Render.swift              --render mode for screenshots
hooks/claudebar-hook.sh     Claude Code hook
install.sh                  Installer / uninstaller
```

## Known limitations

- Reset times are shown in Indian Standard Time.
- Only the account logged in to the default Claude Code config (`~/.claude`) is tracked.
- ClaudeBar is not affiliated with or endorsed by Anthropic.

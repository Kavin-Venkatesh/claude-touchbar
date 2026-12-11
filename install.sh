#!/bin/bash
# ClaudeBar installer.
#
#   ./install.sh              build, install app + hooks, start at login
#   ./install.sh --no-hooks   same, but leave ~/.claude/settings.json alone
#   ./install.sh --uninstall  remove app, LaunchAgent and hooks (keeps a settings backup)
set -euo pipefail

APP_NAME="ClaudeBar"
BUNDLE_ID="dev.local.claudebar"
APP_DIR="$HOME/Applications"
APP="$APP_DIR/$APP_NAME.app"
DATA="$HOME/.claude/claudebar"
HOOK="$DATA/claudebar-hook.sh"
SETTINGS="${CLAUDEBAR_SETTINGS:-$HOME/.claude/settings.json}"
AGENT="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
HERE="$(cd "$(dirname "$0")" && pwd)"

log() { printf '\033[1;33m==>\033[0m %s\n' "$*"; }

backup_settings() {
  [ -f "$SETTINGS" ] || return 0
  local b="$SETTINGS.bak-claudebar-$(date +%Y%m%d%H%M%S)"
  cp "$SETTINGS" "$b"
  log "Backed up settings to $b"
}

# Remove every hook entry whose command mentions claudebar-hook.sh, then drop empty groups/events.
JQ_STRIP='
  if .hooks then
    .hooks |= (with_entries(
      .value |= (map(.hooks |= map(select((.command // "") | contains("claudebar-hook.sh") | not)))
                 | map(select((.hooks | length) > 0)))
    ) | with_entries(select((.value | length) > 0)))
    | if (.hooks | length) == 0 then del(.hooks) else . end
  else . end'

add_hooks() {
  log "Adding hooks to $SETTINGS"
  [ -f "$SETTINGS" ] || echo '{}' >"$SETTINGS"
  backup_settings
  tmp=$(mktemp)
  jq --arg hook "$HOOK" "($JQ_STRIP)"'
    | reduce (
        ["SessionStart", null, 10], ["UserPromptSubmit", null, 10], ["PreToolUse", null, 10],
        ["PostToolUse", null, 10], ["PostToolUseFailure", null, 10], ["PermissionRequest", null, 60],
        ["Notification", "elicitation_dialog|elicitation_url_dialog", 10], ["Stop", null, 10],
        ["StopFailure", null, 10], ["PreCompact", null, 10], ["SessionEnd", null, 10]
      ) as [$ev, $matcher, $timeout] (.;
        .hooks[$ev] = ((.hooks[$ev] // []) + [
          ({hooks: [{type: "command", command: ("bash \u0027" + $hook + "\u0027 " + $ev), timeout: $timeout}]}
           + (if $matcher then {matcher: $matcher} else {} end))
        ]))' "$SETTINGS" >"$tmp"
  jq -e . "$tmp" >/dev/null && mv "$tmp" "$SETTINGS"
}

stop_agent() {
  launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
  pkill -x "$APP_NAME" 2>/dev/null || true
}

# Internal: settings-only steps (used for testing against a copy via CLAUDEBAR_SETTINGS).
case "${1:-}" in
  --settings-add)   add_hooks; exit 0 ;;
  --settings-strip) tmp=$(mktemp); jq "$JQ_STRIP" "$SETTINGS" >"$tmp" && mv "$tmp" "$SETTINGS"; exit 0 ;;
esac

if [ "${1:-}" = "--uninstall" ]; then
  stop_agent
  rm -f "$AGENT"
  rm -rf "$APP"
  if [ -f "$SETTINGS" ] && grep -q claudebar-hook.sh "$SETTINGS"; then
    backup_settings
    tmp=$(mktemp); jq "$JQ_STRIP" "$SETTINGS" >"$tmp" && mv "$tmp" "$SETTINGS"
    log "Removed ClaudeBar hooks from settings.json"
  fi
  rm -rf "$DATA"
  log "ClaudeBar uninstalled"
  exit 0
fi

command -v jq >/dev/null || { echo "jq is required"; exit 1; }
command -v swift >/dev/null || { echo "Install Command Line Tools: xcode-select --install"; exit 1; }

log "Building"
(cd "$HERE" && swift build -c release)
BIN="$(cd "$HERE" && swift build -c release --show-bin-path)/$APP_NAME"

log "Installing $APP"
stop_agent
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
cat >"$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign "${CLAUDEBAR_SIGN_IDENTITY:--}" "$APP" >/dev/null 2>&1 || true

log "Installing hook"
mkdir -p "$DATA/sessions" "$DATA/responses"
cp "$HERE/hooks/claudebar-hook.sh" "$HOOK"
chmod +x "$HOOK"

[ "${1:-}" = "--no-hooks" ] || add_hooks

log "Registering LaunchAgent (starts at login, restarts on crash)"
mkdir -p "$(dirname "$AGENT")"
cat >"$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$BUNDLE_ID</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/$APP_NAME</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
</dict></plist>
PLIST
launchctl bootstrap "gui/$(id -u)" "$AGENT"

log "Done. ClaudeBar is running — tap Clawd in the Touch Bar Control Strip."
log "New Claude Code sessions pick up the hooks; restart sessions that were already open."

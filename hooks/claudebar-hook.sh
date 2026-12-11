#!/bin/bash
# ClaudeBar hook — records Claude Code session state for the Touch Bar app.
#
# Usage (from ~/.claude/settings.json):  claudebar-hook.sh <EventName>
# Reads the hook JSON on stdin and writes ~/.claude/claudebar/sessions/<session_id>.json.
#
# PermissionRequest:
#   - inside Herdr  -> record the request and return at once; the terminal dialog shows as
#                      usual and the app answers it by sending keys to the Herdr pane.
#   - outside Herdr -> if the app is running, wait (up to CLAUDEBAR_PERMISSION_TIMEOUT s)
#                      for an answer file from the Touch Bar; on timeout fall back to the
#                      normal terminal dialog.
set -u

event="${1:-}"
root="$HOME/.claude/claudebar"
sessions="$root/sessions"
responses="$root/responses"
mkdir -p "$sessions" "$responses" 2>/dev/null || exit 0
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)
sid=$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)
[ -n "$sid" ] || exit 0
file="$sessions/$sid.json"

if [ "$event" = "SessionEnd" ]; then
  rm -f "$file"
  exit 0
fi

# Find the claude process that owns this session (for liveness checks in the app).
claude_pid=""
pid=$PPID
for _ in 1 2 3 4 5 6; do
  [ -n "$pid" ] && [ "$pid" -gt 1 ] 2>/dev/null || break
  comm=$(ps -o comm= -p "$pid" 2>/dev/null)
  case "$comm" in *claude*) claude_pid=$pid; break ;; esac
  pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
done

prev='{}'
[ -f "$file" ] && prev=$(cat "$file" 2>/dev/null || echo '{}')
jq -e . >/dev/null 2>&1 <<<"$prev" || prev='{}'

# A slow PostToolUse hook can finish after the Stop hook; don't let it undo "done".
case "$event" in
  PreToolUse|PostToolUse|PostToolUseFailure)
    if [ "$(jq -r '.event // ""' <<<"$prev")" = "Stop" ]; then
      prev_updated=$(jq -r '.updated // 0' <<<"$prev")
      [ $(( $(date +%s) - prev_updated )) -le 3 ] && exit 0
    fi ;;
esac

# Tiny event log (last ~200 lines) for debugging.
log="$root/events.log"
printf '%s %s %s\n' "$(date +%H:%M:%S)" "${sid:0:8}" "$event" >>"$log"
[ "$(wc -l <"$log")" -gt 400 ] && tail -n 200 "$log" >"$log.tmp" && mv -f "$log.tmp" "$log"

# One-line summary of a tool call.
summary() {
  jq -r '
    (.tool_name // "") as $t | (.tool_input // {}) as $i |
    if   $t == "Bash"                         then ($i.command // "")
    elif ($t | test("^(Edit|Write|Read|MultiEdit|NotebookEdit)$")) then (($i.file_path // $i.notebook_path // "") | split("/") | last)
    elif $t == "WebFetch"                     then ($i.url // "")
    elif $t == "WebSearch"                    then ($i.query // "")
    elif ($t | test("^(Grep|Glob)$"))         then ($i.pattern // "")
    elif ($t | test("^(Task|Agent)$"))        then ($i.description // "")
    else ([$i[]? | strings] | first // "")
    end | gsub("[\\n\\t]+"; " ") | .[0:300]' <<<"$input" 2>/dev/null
}

state="" tool="" detail="" permission="null"
case "$event" in
  SessionStart)      state="ready" ;;
  UserPromptSubmit)  state="working"; detail=$(jq -r '(.prompt // "") | gsub("[\\n\\t]+"; " ") | .[0:120]' <<<"$input") ;;
  PreToolUse)        state="working"; tool=$(jq -r '.tool_name // ""' <<<"$input"); detail=$(summary) ;;
  PostToolUse|PostToolUseFailure)
                     state="working"; tool=$(jq -r '.tool_name // ""' <<<"$input"); detail=$(summary) ;;
  PreCompact)        state="working"; tool="Compact"; detail="Compacting conversation" ;;
  Notification)      state="needs_input"; detail=$(jq -r '.message // "Claude needs your input"' <<<"$input") ;;
  Stop)              state="done" ;;
  StopFailure)       state="error"; detail=$(jq -r '.error // .message // "Request failed"' <<<"$input") ;;
  PermissionRequest)
    state="needs_permission"
    tool=$(jq -r '.tool_name // ""' <<<"$input")
    detail=$(summary)
    req_id="$(date +%s)-$$"
    mode="blocking"
    [ -n "${HERDR_PANE_ID:-}" ] && mode="herdr"
    permission=$(jq -n --arg id "$req_id" --arg tool "$tool" --arg detail "$detail" --arg mode "$mode" \
      '{id:$id, tool:$tool, detail:$detail, mode:$mode}')
    ;;
  *) exit 0 ;;
esac

write_state() { # $1=state $2=permission-json
  local tmp="$file.$$.tmp"
  jq -n \
    --argjson prev "$prev" \
    --arg sid "$sid" --arg state "$1" --arg tool "$tool" --arg detail "$detail" \
    --argjson permission "$2" \
    --arg cwd "$(jq -r '.cwd // ""' <<<"$input")" \
    --arg transcript "$(jq -r '.transcript_path // ""' <<<"$input")" \
    --arg pane "${HERDR_PANE_ID:-}" --arg socket "${HERDR_SOCKET_PATH:-}" \
    --arg pid "$claude_pid" --arg event "$event" \
    --argjson updated "$(date +%s)" '
    {
      session_id: $sid,
      state: $state,
      event: $event,
      tool: (if $tool != "" then $tool else ($prev.tool // "") end),
      detail: (if $detail != "" then $detail else (if $state == "done" or $state == "ready" then "" else ($prev.detail // "") end) end),
      cwd: (if $cwd != "" then $cwd else ($prev.cwd // "") end),
      transcript_path: (if $transcript != "" then $transcript else ($prev.transcript_path // "") end),
      herdr_pane: (if $pane != "" then $pane else ($prev.herdr_pane // "") end),
      herdr_socket: (if $socket != "" then $socket else ($prev.herdr_socket // "") end),
      pid: (if $pid != "" then ($pid | tonumber) else ($prev.pid // null) end),
      permission: $permission,
      turn_started: (if $event == "UserPromptSubmit" then $updated else ($prev.turn_started // $updated) end),
      updated: $updated
    }' >"$tmp" 2>/dev/null && mv -f "$tmp" "$file"
}

write_state "$state" "$permission"

[ "$event" = "PermissionRequest" ] || exit 0
[ -z "${HERDR_PANE_ID:-}" ] || exit 0          # Herdr mode: the app answers via send-keys
pgrep -qx ClaudeBar 2>/dev/null || exit 0      # app not running: normal terminal dialog

# Blocking mode: wait for the Touch Bar answer.
req_id=$(jq -r '.id' <<<"$permission")
answer_file="$responses/$req_id"
timeout="${CLAUDEBAR_PERMISSION_TIMEOUT:-25}"
deadline=$(( $(date +%s) + timeout ))
answer=""
while [ "$(date +%s)" -lt "$deadline" ]; do
  if [ -f "$answer_file" ]; then answer=$(cat "$answer_file"); rm -f "$answer_file"; break; fi
  sleep 0.2
done

case "$answer" in
  allow)
    write_state "working" "null"
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
    ;;
  deny)
    write_state "working" "null"
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied from the Touch Bar"}}}'
    ;;
  *)  # timeout or "terminal": let Claude Code show its own dialog
    write_state "needs_permission" "$(jq -c '.mode = "terminal"' <<<"$permission")"
    ;;
esac
exit 0

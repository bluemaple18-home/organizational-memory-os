#!/bin/sh
IN="$(cat)"
printf '%s HOOK %s\n' "$(date -u +%FT%TZ)" "$(printf '%s' "$IN" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get("session_id"),d.get("source"))')" >> "/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/evidence/ids.log"
printf '%s' "$IN" | HOME="/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/home" OMOS_SESSION_STATE_DIR="/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/state" "/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/home/.omos/personal-memory/bin/omos-personal-memory-session-start" --host "Claude Code" --runtime-scope-mode EMPLOYEE_PRIVATE

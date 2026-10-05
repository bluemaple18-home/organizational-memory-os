#!/bin/sh
set -eu
# 只透過 Host 的每-session Bash 環境檔隔離產品 CLI，不改 parent Host 的登入 HOME。
# 若 Host 沒提供此接點，就停止腳架，不再輸出可繼續驗收的提示。
: "${CLAUDE_ENV_FILE:?測試環境缺少 CLAUDE_ENV_FILE，請停止驗收}"
printf '%s\n' \
  "export HOME='/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/home'" \
  "export OMOS_PERSONAL_MEMORY_STORE='/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/home/.omos/personal-memory/personal.db'" \
  "export OMOS_SESSION_STATE_DIR='/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/state'" >> "$CLAUDE_ENV_FILE"
IN="$(cat)"
printf '%s HOOK %s\n' "$(date -u +%FT%TZ)" "$(printf '%s' "$IN" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get("session_id"),d.get("source"))')" >> "/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/evidence/ids.log"
printf '%s' "$IN" | HOME="/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/home" OMOS_SESSION_STATE_DIR="/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/state" "/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/home/.omos/personal-memory/bin/omos-personal-memory-session-start" --host "Claude Code" --runtime-scope-mode EMPLOYEE_PRIVATE

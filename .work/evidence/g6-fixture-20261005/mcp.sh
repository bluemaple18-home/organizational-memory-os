#!/bin/sh
set -eu
printf '%s MCP  %s\n' "$(date -u +%FT%TZ)" "${CLAUDE_CODE_SESSION_ID}" >> "/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/evidence/ids.log"
# 沿用這份安裝產物的 Host 註冊設定；不可讓模型自行提供 authority。
exec env HOME="/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/home" \
  OMOS_HOST="Claude Code" OMOS_RUNTIME_SCOPE_MODE="EMPLOYEE_PRIVATE" \
  OMOS_PERSONAL_MEMORY_STORE="/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/home/.omos/personal-memory/personal.db" \
  OMOS_SESSION_STATE_DIR="/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/state" \
  "/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/home/.omos/personal-memory/bin/omos-personal-memory-mcp" "$@"

#!/bin/sh
printf '%s MCP  %s\n' "$(date -u +%FT%TZ)" "${CLAUDE_CODE_SESSION_ID}" >> "/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/evidence/ids.log"
exec env HOME="/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/home" OMOS_SESSION_STATE_DIR="/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/state" "/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i/home/.omos/personal-memory/bin/omos-personal-memory-mcp" "$@"

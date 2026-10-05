# G6-a：受限支援與可操作的接續指引

- objective：`-c` 無法綁定時，維持拒絕並指引使用者明確 `--resume <原 ID>`；不宣稱修好 -c。
- scope：MCP 拒絕呈現、SessionStart 回報原 ID 的接續指令、INSTALL/skill、既有 G6 持久測試。
- baseline：c1e32e3；隔離 worktree 沿用，branch=codex/emem-g6a-resume-guidance。
- decision：Owner 授權 A/B 方向裁量與開工，選 A。B 的 CLAUDE_ENV_FILE 僅保證後續 Bash；MCP 先於 hook 啟動，不能當成已驗證的 MCP 接點。這是 bounded presentation 修補，不加 writer/registry、runtime 或 authority。
- constraints：不得改 runtime.rb / contract.rb / support.rb / 規格；不納入 A 的 0968ea7；不改 visibility 詞彙；B4、D1～D3 DEFERRED；不 merge/push/install 正式環境。
- acceptance：真 stdio 的 ID 不符仍拒絕讀寫/capture/closeout且無資料副作用；回應有恢復指引、不能把 MCP 的新 ID 當原 ID；hook 提供自己的原 ID，startup/resume 均可用且不依賴週期提示；Codex 不套用 Claude 指令；明確原 ID 重新啟動 MCP 可讀；持久回歸及四套 conformance 不下降。
- evidence：Owner 指定 .work/handoff/EMEM-G6A-MECHANISM-FINDING-20261005.md 與 .work/evidence/g6a/round1.log、round2.log（位於 main）；採用原有真 Host 證據，不另付費重跑機制觀測。CodeGraph 此 worktree 本 session 已確認無 index，使用 rg。
- evidence：官方 https://code.claude.com/docs/en/hooks#persist-environment-variables 僅承諾 subsequent Bash commands；不是能更改已啟動 MCP env 的證據。
- status：READY_FOR_TARGETED_REVIEW；基準 3b=87/87、G6 entry=3 tests / 22 assertions；修補後四套 conformance 全過，G6 entry=6 tests / 78 assertions。
- handoff：.work/handoff/EMEM-G6A-RESUME-GUIDANCE-20261005.md。獨立複核前不宣告 G6-a 根治或整體 GO。
- limits：這是 Owner 授權的支援邊界方案，不是 -c 根治；先前真人同-session 驗收仍不涵蓋 -c。

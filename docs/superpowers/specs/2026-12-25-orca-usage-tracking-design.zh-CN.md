---
summary: "参考 520kurumi/orca-agy-usage-monitor，为 CodexBar 增加在 Orca 中使用 Claude、Codex、Antigravity 的本地用量统计能力（技术设计终稿 v4）。"
read_when:
  - 评审或实现 CodexBar 的 Orca 本地用量统计
  - 调整 Antigravity / Codex / Claude 的本地扫描根路径、去重、会话窗口、性能指标或配置项
---

# CodexBar 集成 Orca 本地用量统计（Claude / Codex / Antigravity）设计

**状态：** 终稿 v4（已完成全链路源码核验、本机线格式实测与测试契约对齐，进入实施阶段）

**日期：** 2026-12-25

**参考实现：** [520Kurumi/orca-agy-usage-monitor](https://github.com/520kurumi/orca-agy-usage-monitor)（结合 CodexBar 既有 `AntigravityLocalReader` / `CostUsageScanner` / `OpenCodeLocalHistoryAdapter` / `SpendDashboardController` / `SpendSessionPerformanceView`）

---

## 一、概述与已确认决策

用户在使用 **Orca**（多 Agent IDE）运行 **Antigravity (`agy`)**、**Codex** 和 **Claude Code** 时，Orca 会对部分或全部 Agent 分配独立运行目录（尤其是 Antigravity 的 `agy-sessions/<slot>` 与 Codex 的 `codex-runtime-home`），导致 CodexBar 仅扫默认 CLI 路径时出现漏统、需要手工寻址、或缺失缓存写入 / 耗时 / 会话明细等指标。

### 已确认的 5 项产品决策

1. **以本机实测为准**：已完成本机 `~/Library/Application Support/orca/`、`~/.codex/`、`~/.claude/` 目录结构与真实 Antigravity SQLite / Protobuf 线格式核实（详见第二章）。
2. **统一开关、默认开启**：提供全局开关 **`orcaLocalHistoryEnabled`（默认 `true`）**，位于 `Usage & Spend` 面板底部数据控制区（`PreferencesSpendDashboardPane.swift`，与 `Include OpenCodex usage logs` 并列），一次控制 Antigravity / Codex / Claude 三家的 Orca 本地历史纳入；同时为 Claude 补充可选的「额外 Claude 配置目录」列表（`claudeAdditionalConfigHomes`），覆盖自定义 `CLAUDE_CONFIG_DIR`。
3. **合并展示**：Orca 产生的三家本地用量全部**合并**进 CodexBar 现有的 **Antigravity / Codex / Claude** 三个 Provider（菜单栏、Usage & Spend 仪表盘、会话浏览器、Workspaces 检查器、CLI / Serve），跨目录自动去重，不新建独立 `orca` Provider。
4. **全量实施（Phase 1–4 一次性完成）**：涵盖三家目录打通、Antigravity Protobuf 精度补齐（`cacheWrite`、`fallbackUsage`、`stepIndices` 时间戳恢复）、Antigravity 窗口化会话明细与 TTFT/耗时/速度性能面板、菜单栏与 CLI `--group-by session` 支持、本地化、文档与完整单元测试。
5. **忽略 Orca 实时配额**：不调用 `orca account list --json`，不改动三家既有的实时配额获取链路（OAuth / CLI / Web / statusLine），也不改动 `AntigravityOfflineStore.countConversations` 离线配额兜底探针。

### 非目标与红线约束

- **绝不触发 Keychain 弹窗或读取外部凭据**：不读取 `auth.json`、`.credentials.json`、`ai-vault`、Cookies 或 `log/acp-server-*.log` 中的登录邮箱（严格遵守 `AGENTS.md` Provider 数据隔离与隐私边界）。
- **绝不伪造时间戳**：与 `orca-agy-usage-monitor` 回退到 `fileMtime` / `Date.now()` 不同，CodexBar 坚持无可靠事件时间戳时绝不按文件修改时间入账。
- **绝不污染宿主单测环境**：严格接入 `TestProcessSafety`，单测进程在未显式注入合成 `HOME` 时绝不扫描宿主机真实 `~/Library/Application Support/orca/`。
- **绝不暴露未发布模型名**：代码、配置示例与测试夹具仅使用已公开发布的模型名或清晰虚构的测试名（如 `fixture-model-a`）。
- **零新增外部依赖**：复用系统 `SQLite3`/`CSQLite3`、现有 `AntigravityProtoReader` 与 `CostUsageScanner`。
- **不同步本机路径与 Orca 开关**：`orcaLocalHistoryEnabled` 与 `claudeAdditionalConfigHomes` 均不写入 `SyncModels.swift`（`SyncedPreferences` / `ProviderIntentPayload`），避免跨 Mac iCloud 同步污染其他设备路径。

---

## 二、本机核实结论（2026-12-25 实测与终稿复核）

### 2.1 三家实际落盘核实

| Provider | 实测存在路径 | 实测结论与设计影响 |
| --- | --- | --- |
| **Antigravity (AGY)** | • `~/Library/Application Support/orca/agy-sessions/<hash>/conversations/*.db`（实测 25+ 活跃槽位）<br>• `~/Library/Application Support/orca/agy-sessions/<hash>/conversation_summaries.db`（每槽位均存在）<br>• `~/Library/Application Support/orca/acp-text-task-homes/antigravity/` | 1) 核心数据源确认在 `agy-sessions/<hash>/conversations/*.db`；<br>2) 实测 `conversation_summaries.db` 含表 `conversation_summaries(conversation_id text PRIMARY KEY, title text NOT NULL DEFAULT "", ...)`，可只读安全截取 `substr(title, 1, 256)` 补充会话标题；<br>3) `agy-sessions/<hash>/builtin/skills/conversations` 为内置技能目录，非会话 DB 目录，按直接子目录 `<slot>/conversations` 匹配天然不受干扰。 |
| **Codex** | • `~/Library/Application Support/orca/codex-runtime-home/home/`（目录存在）<br>• `~/.codex/sessions/`、`~/.codex/archived_sessions/`、`~/.codex/state_5.sqlite` | 1) Orca 默认模式直接共用 `~/.codex/sessions`（CodexBar 已扫描）；<br>2) 隔离运行时配置下会写入 `codex-runtime-home/home/{sessions,archived_sessions}`（部分版本可能写入 `codex-runtime-home/{sessions,archived_sessions}`）及同级 `state_<N>.sqlite` / `session_index.jsonl`；<br>3) 多根发现同时兼容两套层级，目录不存在或为空时零开销跳过，与 `~/.codex` 按规范路径及 `responseID` 自动去重。 |
| **Claude Code** | • `~/.claude/projects/` + `~/.claude/orca-agent-view.json`<br>• `~/Library/Application Support/orca/claude-agent-view/<hash>/orca-agent-view/`（仅插件/hook，不含 transcript） | 1) Orca 标准模式下 Claude Code 直接写入 `~/.claude/projects/**/*.jsonl`（CodexBar 已扫描）；<br>2) 启用隔离配置目录或自定义 `CLAUDE_CONFIG_DIR` 时，transcript 落入对应目录的 `projects/` 下；<br>3) 除 Orca 根目录有界探测（跳过无关目录）外，同步提供 `claudeAdditionalConfigHomes` 覆盖任意自定义 `CLAUDE_CONFIG_DIR`。 |

### 2.2 真实 Orca Antigravity SQLite 与 Protobuf 线格式实测

表结构为 `trajectory_meta`、`steps(idx, step_type, status, has_subtrajectory, metadata, ...)`、`gen_metadata(idx, data, size)`，核实以下 4 项事实：

1. **`chatModel.#9.#4` 内嵌时间戳全量缺失**：Orca 记录均依赖 `steps` 表恢复时间戳。
2. **双索引并存，且 `stepIndices` 同时包含 LLM 生成步与派生工具步**：
   - `gen_metadata.data` 顶层同时存在 `field 2`（`stepIndices`）与 `field 4`（`stepUUID`）；
   - 单轮并发工具调用时，`stepIndices` 同时包含 `step_type == 15`（LLM 生成步）与 `step_type == 132`（工具执行步）；
   - 时间戳恢复、耗时回退推导与 `status IN (6, 7)` 失败/取消判定严格只绑定唯一归属的 LLM 生成步，绝不因后续工具步失败误杀 LLM 性能样本。
3. **Token 字段语义与防翻倍边界**：
   - `field 2` = 未缓存新输入、`field 4` = 缓存写入、`field 5` = 缓存读取、`field 9` = 思考输出、`field 10` = 正文输出、`field 3` = 总输出；
   - `field 3` 必须在整条 `Usage` 解码完成后、且 `output == 0 && reasoning == 0` 时才作为 `output` 兜底，防止纯思考轮翻倍计费。
4. **耗时字段交叉印证**：
   - `chat.#11`（`ttft` Duration）与 `chat.#12`（`stream` Duration）满足 `steps.metadata.#6 - #1 == chat.#11` 与 `steps.metadata.#7 - #1 == chat.#11 + chat.#12`；
   - 整轮总耗时恒为 `durationMs = ttftMs + streamMs`，缺失时由归属生成步 `#7 - #1` 与 `#6 - #1` 回退推导。

---

## 三、方案架构

```mermaid
flowchart LR
    subgraph Switch["全局设置（默认开启 + 测试安全隔离）"]
        CFG["orcaLocalHistoryEnabled = true\n(SpendDashboardPane / CLI defaults)"]
        TPS["TestProcessSafety\n(无合成 HOME 的单测自动阻断宿主真实目录)"]
    end

    subgraph Sources["本地只读数据源"]
        AGY_O["Orca: agy-sessions/&lt;slot&gt;/conversations/*.db\n+ conversation_summaries.db"]
        AGY_D["默认: ~/.gemini/antigravity*/*.db"]
        CDX_O["Orca: codex-runtime-home/**/sessions/*.jsonl\n+ archived_sessions + state_*.sqlite"]
        CDX_D["默认: ~/.codex/{sessions,archived_sessions}"]
        CLD_O["Orca 托管目录 / claudeAdditionalConfigHomes"]
        CLD_D["默认: ~/.claude/projects + Desktop + cswap"]
    end

    subgraph Core["CodexBarCore"]
        PATHS["OrcaLocalPaths"]
        AR["AntigravityLocalReader\n(+cacheWrite / stepIndices / 窗口化 sessions / TTFT)"]
        CSX["CostUsageScanner (Codex)\n(+additionalCodexSessionsRoots)"]
        CSL["CostUsageScanner+Claude\n(+Orca &amp; additionalConfigHomes)"]
        FETCH["CostUsageFetcher"]
    end

    subgraph UI["App / CLI 展示层"]
        MENU["菜单栏卡片 &amp; CostHistoryChartMenuView"]
        DASH["Usage &amp; Spend 仪表盘 + SpendDashboardModel"]
        SESS["SessionUsageBrowser + SpendSessionPerformanceView"]
        WS["Codex Workspaces 检查器"]
        CLI["codexbar cost (--group-by session) / serve"]
    end

    CFG --> PATHS
    TPS --> PATHS
    PATHS --> AR
    PATHS --> CSX
    PATHS --> CSL
    AGY_O --> AR
    AGY_D --> AR
    CDX_O --> CSX
    CDX_D --> CSX
    CLD_O --> CSL
    CLD_D --> CSL
    AR --> FETCH
    CSX --> FETCH
    CSL --> FETCH
    FETCH --> MENU
    FETCH --> DASH
    FETCH --> WS
    DASH --> SESS
    FETCH --> CLI
```

---

## 四、数据模型、安全隔离与关键契约

### 4.1 统一路径解析器 (`Sources/CodexBarCore/OrcaLocalPaths.swift`)

- **macOS**：`<resolvedHome>/Library/Application Support/orca`
- **Linux**：`${XDG_CONFIG_HOME:-<resolvedHome>/.config}/orca`（仅接受 `/` 开头的绝对 `XDG_CONFIG_HOME`）
- **`TestProcessSafety` 宿主保护**：当 `TestProcessSafety.isRunning || TestProcessSafety.isRunningUnderTests(environment: environment)` 为真时，仅当调用方显式传入非宿主真实主目录的合成 `environment["HOME"]`（或 Linux `XDG_CONFIG_HOME`）或显式传入合成 `homeDirectory` 时才返回路径；否则返回 `nil`，杜绝单测误扫开发机真实 Orca 目录。
- **三家安全目录解析**：
  - `antigravitySessionsRoot(environment:homeDirectory:)` → `<orcaData>/agy-sessions`
  - `codexSessionsRoots(environment:homeDirectory:fileManager:)` → 依次校验 `<orcaData>/codex-runtime-home/home/{sessions,archived_sessions}` 与 `<orcaData>/codex-runtime-home/{sessions,archived_sessions}`；校验中间目录与目标目录均为非符号链接真实目录，按规范路径保序去重。
  - `claudeProjectsRoots(environment:homeDirectory:fileManager:)` → 在 `<orcaData>` 下执行有界遍历（最大深度 3、最多访问 512 项、跳过隐藏目录与任何符号链接及已知无关目录 `Cache`/`Code Cache`/`GPUCache`/`DawnWebGPUCache`/`DawnGraphiteCache`/`Partitions`/`Session Storage`/`Local Storage`/`IndexedDB`/`blob_storage`/`Crashpad`/`logs`/`log`/`agy-sessions`/`chat-scratch`/`codex-runtime-home`/`claude-agent-view`/`acp-text-task-homes`/`ai-vault`/`plugins`/`plugins-data`/`dictionaries`/`shared_proto_db`/`VideoDecodeStats`），收集真实非符号链接 `projects/` 目录并按规范路径去重。

### 4.2 配置键与默认值

- **UserDefaults `"orcaLocalHistoryEnabled"`（默认 `true`，不同步 iCloud）**：
  - `SettingsStoreState` / `SettingsStore.init`（`initialBool("orcaLocalHistoryEnabled", fallback: true)`） / `SettingsStore+Defaults.swift`（`setCostDefault` + `noteBackgroundWorkSettingsChanged()`）。
  - CLI / Serve：`Self.boolFromAppDefaults("orcaLocalHistoryEnabled") ?? true`。
  - Core 低层 API 默认参数保持 `includeOrcaSessions: Bool = false`，由上层（App / CLI / Serve）显式传入，避免影响低层纯单元夹具。
- **`ProviderConfig.claudeAdditionalConfigHomes: [String]?`（仅本机，不入 `SyncModels.swift`，保留于 `fetchIdentityConfig`）**。

### 4.3 Antigravity Protobuf、SQLite、窗口化会话与性能契约

1. **`AntigravityProtoReader`**：
   - `ParsedUsage` 新增 `cacheWrite = 0`（field 4）；`field 3` 移至循环后且仅当 `output == 0 && reasoning == 0` 时兜底 `output`；`responseID` 缺失时回退 `field 12`。
   - `ParsedTurn` 新增 `stepIndices: [Int64] = []`（root `#2`，兼容 wire 2 packed 与 wire 0 repeated，上限 4096）、`requestID: String?`（chat `#20` map key `"request_id"`，软失败）、`ttftMs: Int?`（chat `#11` Duration，0...3_600_000 软失败）、`streamMs: Int?`（chat `#12` Duration，0...3_600_000 软失败）、`stepFirstTokenAtMs: Int64?`、`stepCompletedAtMs: Int64?`、`stepFailedOrCanceled: Bool = false`。
   - `chat.#4` 与 `chat.#17.#2` 独立解码，绝不互覆身份字段。
   - `StepMetadata` 新增 `firstTokenAtMs: Int64?`（`#6`，软失败）与 `completedAtMs: Int64?`（`#7`，软失败）。
2. **`AntigravityLocalJSONL` & 去重命名空间**：
   - `AntigravityLocalJSONL` 同步写入 `usage.cacheWrite = write`，`Event.cacheWrite` 与 `turn.usage?.cacheWrite` 一致。
   - 请求去重区分 `ResponseIdentity(session, kind: .response | .request, id)`，优先 `responseID`，无 `responseID` 时回退 `requestID`。
   - `AntigravityLocalScanCache` `ScanCacheHeader.version = 2`。
3. **`AntigravityLocalSQLite` 严格兼容既有预算/测试契约（v4 终稿固化）**：
   - **`steps` 表仅在 `!rows.pendingTimestampRows.isEmpty` 时探测与扫描**（严格保持既有测试契约：`optional steps scan does not exhaust embedded timestamp usage rows` 与 `embedded timestamps do not spend schema budget discovering optional steps`；真实 Orca DB 均缺少内嵌时间戳故必然触发 `steps` 扫描，而带内嵌时间戳且含 `#11/#12` 的 DB 仍直接生成性能样本）。
   - `pendingTimestampRows` 纳入 `turn.timestampMs == nil && (turn.stepUUID != nil || !turn.stepIndices.isEmpty)` 的行。
   - 单次 `PRAGMA main.table_xinfo('steps')` 返回可用列集合，按需在原 3 列后固定追加 `step_type, status`（索引 `3, 4`），不改变 `SQLProgress.readPayload` 列 `0, 1, 2` 逻辑与既有 `schemaColumns` 计数。
   - 恢复优先级：
     1. 内嵌 `chat.#9.#4`；
     2. `stepUUID != nil` 严格沿用既有 `stepUUID`/`botID` 精确与位置恢复（若未命中则仍严格 fail-closed，绝不降级到 `stepIndices`），同时记录匹配生成步的 `status` 与 `#6/#7`；
     3. 仅当 `stepUUID == nil && !stepIndices.isEmpty` 时，在 `steps` 中查 `stepIndices` 对应唯一 `idx`（遇重复 `idx` 拒绝）：若库含 `step_type` 列则优先选唯一 `step_type == 15` 的生成步（多条 `step_type == 15` 视为冲突放弃）；无 `step_type` 列时取 `stepIndices` 中最小 `idx` 且具唯一有效时间戳的步；同时记录该唯一归属生成步的 `status IN (6, 7)` 与 `#6/#7`。仍绝不回退文件 `mtime`。
4. **窗口化会话明细 (`CostUsageSessionBreakdown`) 与性能样本 (`CostUsageTurnPerformanceSample`)**：
   - `AntigravityLocalReader.makeDailyReportWithStatus` 支持可选 `sessionWindow: ClosedRange<String>? = nil`（由 `CostUsageFetcher.loadAntigravityLocalSnapshot` 按 `CostReportingPeriod.rolling(days: historyDays)` 的首尾日键传入；直接调用无窗口时输出全量会话）。
   - 仅聚合落入窗口内的去重事件，确保 `sum(sessions) == windowed daily.summary`；会话级 `inputTokens = newInput + cacheRead + cacheWrite`，`cachedInputTokens = cacheRead`，`outputTokens = output + reasoning`，`reasoningTokens = reasoning`，`modelBreakdowns` 同步归一化。
   - 性能样本：优先 `ttftMs + streamMs`（`firstTokenMs = ttftMs`），否则取归属生成步 `completedAt - createdAt`（`0 < delta <= 3_600_000`）与 `firstTokenAt - createdAt`；剔除 `stepFailedOrCanceled == true`；按 `completedAt` 所在本地日落入窗口过滤（跨午夜完成但无当日请求时保留该会话承载性能样本）；模型为 `"unknown"` 时 `model = nil`；识别已知后缀 `-low`/`-medium`/`-high`/`-xhigh` 提取 `reasoningEffort`。
   - `conversation_summaries.db` 标题补充使用**独立轻量 `Budget`**（最多 64 库、4 MiB、每批 ≤ 100 ID、`substr(title, 1, 256)`），绝不计入主 `DailyReportResult.statistics` 或改动 `coverage`。

### 4.4 Codex 多根一致性（覆盖菜单栏、SpendDashboard `.liveSystem` 与 Workspaces 检查器）

- `CostUsageScanner.Options` 新增 `var additionalCodexSessionsRoots: [URL] = []`；`codexSessionsRoots(options:)` 追加后按 `codexPathKey` 保序去重。
- **三处共享 `CostUsageStore` 的消费者 100% 统一根列表与 `rootsFingerprint`**：
  1. **菜单栏 `UsageStore`**：`shouldIncludeOrcaCodexSessions` 控制 `loadTokenUsageSnapshot`、`hydrateCachedTokenSnapshots`、常规 Catch-up 状态/推进/发布；
  2. **Usage & Spend `SpendDashboardSource`**：`CodexSpendScanRequest` 新增带默认值的 `includeOrcaSessions: Bool = false` 与 `additionalCodexSessionsRoots: [URL] = []`，在 `codexSources` 仅对 `.liveSystem` 且 `homePath == ambientHome` 且 `store.environmentBase["CODEX_HOME"]` 为空且 `settings.orcaLocalHistoryEnabled` 为真时填充，编入 `cacheIdentity`、`SpendDashboardConfiguration.orcaLocalHistoryEnabled` 与 `menuOwnershipFingerprint`，并透传至全部 5 个读写点（`loadCodexSnapshot`、`loadCodexActivity`、`loadCached`、Dashboard Catch-up 状态与推进）；
  3. **Codex Workspaces 检查器**：`CodexWorkspacesInspectorModel.Configuration` 与 `CostUsageFetcher.load{Cached,}CodexLocalProjectUsageSnapshot` 透传 `additionalCodexSessionsRoots`，`CodexLocalProjectUsageIndexer.stableScopeSignature(options:)` 纳入 `additionalCodexSessionsRoots` 指纹，消除与共享 `CostUsageStore` 的 `cacheScopeMismatch`。
- **多 Home 线程标题读取**：`CostUsageFetcher.codexBreakdownsWithMetadata` 扩展支持 `sessionsRoots: [URL]`，按 `session.toolActivitySource?.fileURL` 归属到对应 `<codexHome>` 读取 `state_<N>.sqlite` 与 `session_index.jsonl`。
- **隔离边界**：托管账号（`.managedAccount`）、外部 Profile（`.profileHome`）或显式 `CODEX_HOME` 恒排除 Orca Codex 根。

### 4.5 Claude 多目录、设置页与展示层完整打通

- `ClaudeConfigPaths.costProjectsRoots` 新增默认参数 `includeOrcaSessions: Bool = false`、`additionalConfigHomes: [String] = []`；当 `accountConfigDirectory` 非空时严格仅返回单账号目录。
- `ClaudeProviderImplementation.settingsDirectoryLists` 移除 `guard context.settings.claudeSwapEnabled` 早退，始终展示 `Additional Claude config homes` 目录选择器；`claude-swap` 启用时同步向 `ClaudeCostDeclaration.accepts` 传入包含 Orca 与额外目录的 `scannedRoots`。
- `UsageStore.tokenCostScope` 将 `orcaLocalHistoryEnabled` 与 `claudeAdditionalConfigHomes` 编入 `.antigravity`、`.claude`、`.vertexai`、`.codex` 作用域签名，确保 `includeSettingsRevision == false` 的 SpendDashboard 独立快照也能立即失效重扫。
- **展示层放行**：
  - `SpendDashboardModel.sessionRows`：放行 native `.antigravity` 的 `turnPerformanceSamples`（`toolSource` 仍仅限 native `.codex`）。
  - `SpendDashboardSource.snapshotRevision`：纳入 `session.turnPerformanceSamples.count`。
  - `CostHistoryChartMenuView.showsLocalBreakdowns`：纳入 `.antigravity`，让菜单栏 Cost History 子菜单直接展示 Antigravity 会话并可跳转至 `SessionUsageBrowser`。
  - `CLICostCommand`：拆分为 `costProjectGroupingProviders`（`[.codex, .claude, .pi]`）与 `costSessionGroupingProviders`（`[.codex, .claude, .pi, .antigravity]`）；在 `renderCostText` 中支持未定价 Antigravity 快照在 `--group-by session` 下仍输出会话明细（使用 token-history 标题与提示）。
  - 遵守并更新 `ProviderArchitectureGatekeeperTests` 白名单与 `UserFacingLocalizationCoverageTests`。

---

## 五、变更文件清单

- **Core**：`OrcaLocalPaths.swift`（新增）、`AntigravityLocalScan.swift`、`AntigravityProtoReader.swift`、`AntigravityLocalJSONL.swift`、`AntigravityLocalSQLiteSchema.swift`、`AntigravityLocalSQLite.swift`、`AntigravityLocalReader.swift`、`AntigravityLocalScanCache.swift`、`CostUsageScanner.swift`、`CodexLocalProjectUsageIndexer.swift`、`ClaudeProviderConfig.swift`、`ClaudeConfigPaths.swift`、`CostUsageFetcher.swift`
- **App & CLI**：`SettingsStoreState.swift`、`SettingsStore.swift`、`SettingsStore+Defaults.swift`、`PreferencesSpendDashboardPane.swift`、`AntigravityProviderImplementation.swift`、`ClaudeSettingsStore.swift`、`ClaudeProviderImplementation.swift`、`UsageStore+TokenCost.swift`、`UsageStore+CodexCostCatchUp.swift`、`UsageStore+SpendDashboardCodexCostCatchUp.swift`、`CodexWorkspacesInspectorModel.swift`、`CodexWorkspacesNavigation.swift`、`SpendDashboardController.swift`、`SpendDashboardModel.swift`、`CostHistoryChartMenuView.swift`、`CLICostCommand.swift`、`CLIServeCommand.swift`、`en.lproj/Localizable.strings`、`zh-Hans.lproj/Localizable.strings`
- **Tests & Docs**：`OrcaLocalPathsTests.swift`（新增）、`AntigravityOrcaSessionsTests.swift`、`CodexOrcaSessionsTests.swift`（新增）、`ClaudeOrcaSessionsTests.swift`（新增）、`SpendSessionPerformanceTests.swift`、`ProviderArchitectureGatekeeperTests.swift`、`docs/antigravity.md`、`docs/codex.md`、`docs/claude.md`

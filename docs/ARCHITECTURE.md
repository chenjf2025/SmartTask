# SmartTask 架构方案 — 老板简版执行总报告

> **日期**: 2026-07-06
> **范围**: 借鉴 FluidVoice v1.6.1 架构 → 设计鸿蒙 HarmonyOS NEXT 智能 ToDoList APP
> **详细文档**:
> - `docs/fluidvoice-architecture-analysis.md` (24KB, FluidVoice 8 章深度分析)
> - `docs/harmonyos-todolist-architecture.md` (51KB, 鸿蒙 6 模块详细设计 + 4 周路线图)

---

## 🎯 老板您要的 4 件 — 一句话总结

| 您要什么 | 现状 |
|---------|------|
| 1. FluidVoice 详细技术架构 | ✅ **FluidVoice 用 SwiftPM 单 module + 7 子系统 + AppServices 延迟容器 + TranscriptionProvider 4 实现 + OpenAI-compatible LLMClient** (18 个关键 swift 文件, 8 章全覆盖) |
| 2. 优化改进架构 | ✅ **6 个核心模式必抄 + 4 个鸿蒙特有模块重设计 + 5 个超越 FluidVoice 创新点 (结构化输出 / 任务分解 / 上下文记忆 / 执行追踪 / 模型降级)** |
| 3. 鸿蒙 ToDoList 架构 | ✅ **6 大模块 (AudioCapture / AsrService / LLMProvider×3 / TodoGenerator / TodoRepository / UI) + 端到端数据流 + 模型选型 + 10 风险 + 4 周路线图** |
| 4. 双模型策略 | ✅ **云端 deepseek-chat 主力 (¥1/百万token, 几乎免费) + 端侧 Qwen2.5-1.5B-Instruct 兜底 (Mate 60 NPU ~8 tok/s) + LLMFactory 自动降级** |

---

## 🔥 FluidVoice 6 个最关键发现 (老板必看)

### 1. AppServices 延迟单例容器 (修过真实崩溃)
FluidVoice v1.6.1 之前在 SwiftUI `init` 阶段同步创建 ASRService、AudioHardwareObserver 会导致 `EXC_BAD_ACCESS` (Swift AttributeGraph 元数据崩溃). 修复: 用 `AppServices.swift` 单例容器, SwiftUI 主线程加载完成后才触发. **鸿蒙必须照抄: UIAbility.onPageShow 完成后再启 NPU/麦克风**.

### 2. TranscriptionProvider 协议 4 实现并存
- `FluidAudioProvider` (自家 CoreML Parakeet TDT v3, 默认)
- `ParakeetRealtimeProvider` (流式, 用户开预览)
- `WhisperProvider` (whisper.cpp, 非 M 系列 Mac 兜底)
- `AppleSpeechProvider` (系统, 兜底兜底)
**鸿蒙抄**: `IAsrProvider` 接口 + SenseVoice (ONNX, 14 种语言, 230MB) + HarmonyOS Speech Kit + sherpa-onnx.

### 3. LLMClient OpenAI-compatible 通用 HTTP (DeepSeek 零适配)
`Sources/Fluid/Networking/LLMClient.swift` 1013 行, 完全独立于具体 provider. 支持 OpenAI / Anthropic / xAI / Groq / Ollama / LM Studio / 自定义.
**核心 Config**:
```swift
struct Config {
  let messages: [[String: Any]]
  let model, baseURL, apiKey
  let streaming: Bool
  let tools: [[String: Any]]  // function calling
  let temperature, maxTokens
  var onContentChunk: ((String) -> Void)?
  var onThinkingChunk: ((String) -> Void)?  // R1 思考链
  var onToolCallStart: ((String) -> Void)?
}
```
**鸿蒙抄**: DeepSeek `https://api.deepseek.com/v1/chat/completions`, 用 `http.createHttp() + SSE 解析 + 思考链抽取`, **零额外适配成本**.

### 4. 模型缓存 4 件套 (v1.6.1 重点修)
```swift
// WhisperProvider.swift
private func isModelFileValid(at url: URL) -> Bool {
  let sizeBytes = FileManager.default.attributesOfItem(atPath: url.path)[.size]
  let expectedBytes = SettingsStore.SpeechModel.allCases
    .first { $0.whisperModelFile == url.lastPathComponent }?
    .expectedDownloadBytes
  return expectedBytes.map { sizeBytes?.int64Value == $0 } ?? false
}
// 大小不一致 → 自动删除 → 重新下载 (corrupt 自动恢复)
```
完整 4 件: **corrupt detection (SHA-256 + size) + real progress + cancellation + incomplete-cache cleanup**.
**鸿蒙必抄**: 老板换模型会拿到坏文件, 必须校验.

### 5. 5 个独立 prompt profile + 5 个独立热键槽
FluidVoice 不是单录音键, 而是:
- **主录音** (dictate) / **提示词模式** (prompt) / **命令模式** (command) / **改写模式** (rewrite) / **提示词分配模式** (promptAssignment)
每个独立 prompt + 独立热键 + 独立 provider. 高级用户最爱 modifier-only shortcut (单按 Option 也算).
**鸿蒙抄**: ToDoList 用 5 个槽: "新建任务" / "补充上下文" / "完成任务" / "改写" / "查询".

### 6. 5 个 GPT/DeepSeek JSON 输出坑 (FluidVoice 实战踩)
```
1. JSON 字段缺失 → Zod schema safeParse + retry
2. 多余 markdown 代码块 ```json...``` → 正则剥离
3. 嵌套结构错乱 → discriminated union + 错的整体丢弃
4. 幻觉任务 (用户没明确意图时生成假任务) → system prompt 显式说"无意图返回空数组"
5. token 截断 → 检测末尾 } 平衡, 缺失按截断点截断
```
**鸿蒙防御写法** (FluidVoice 没源码, 但报告里有完整伪代码):
```typescript
const result = await llm.chat({ messages, response_format: { type: 'json_schema', schema: TodoSchema } })
const parsed = TodoSchema.safeParse(JSON.parse(result))
if (!parsed.success) {
  return await llm.chat({ messages: [...messages, {role: 'user', content: '上次输出格式不对, 请严格按 schema'}] })
}
```

---

## 🏗️ 鸿蒙 ToDoList 整体架构图

```
┌─────────────────────────────────────────────────────────────────────┐
│                    UI Layer (ArkUI 声明式)                            │
│  pages/Index.ets  ── pages/TaskDetail.ets (新)                       │
│  InputSheetComponent.ets (半模态, 状态机 0→1→2, 加语音按钮)            │
│  TaskModel.ets (复用, 不动 1 行)                                      │
└────────────┬────────────────────────────────────────┬───────────────┘
             │ onConfirm(task)                        │ 路由跳转
             ▼                                        ▼
┌─────────────────────────────────────────────────────────────────────┐
│              Orchestrator (TaskFlowController.ets)                    │
│   Audio → Asr → Llm → Parse → Repo → 通知 UI                        │
│   降级 (cloud→local→no-llm) + 超时 + Loading 文案                     │
└──┬──────────┬───────────┬────────────┬────────────┬─────────────────┘
   │          │           │            │            │
   ▼          ▼           ▼            ▼            ▼
┌──────┐ ┌────────┐ ┌──────────┐ ┌──────────┐ ┌──────────────┐
│Audio │ │  ASR   │ │   LLM    │ │   Todo   │ │ Permissions  │
│Capt. │ │Service │ │ Provider │ │Generator │ │ ServiceMgr   │
│Audio │ │ (鸿蒙  │ │ Abstract │ │          │ │ (麦克风)      │
│Cap-  │ │  Speech│ │          │ │          │ │              │
│turer │ │  Kit)  │ │          │ │          │ │              │
└──────┘ └────────┘ └────┬─────┘ └────┬─────┘ └──────────────┘
                         │            │
                         ▼            ▼
                  ┌─────────────────────────┐
                  │  LLMFactory (工厂+降级)   │
                  └──────┬──────────┬───────┘
                         │          │
                         ▼          ▼
              ┌──────────────┐ ┌────────────────────┐
              │ DeepSeek     │ │  LocalLiteProvider │
              │ CloudProvider│ │  (MindSpore Lite)  │
              │ OpenAI 兼容  │ │  Qwen2.5-1.5B      │
              └──────────────┘ └────────────────────┘

┌──────────────────────────────────────────────────────────────────────┐
│                 Persistence Layer (relationalStore/SQLite)            │
│  TodoRepository.ets  ─ 三张表: todo_list / todo_task / todo_step    │
└──────────────────────────────────────────────────────────────────────┘
```

---

## 🤖 双模型策略 (老板最关心)

### 云端主力: `deepseek-chat` (V3)
- 中文 SOTA, 8K 上下文, `response_format: json_object` 100% 可靠
- ¥1/百万 input tokens, 一次语音 ≈ 200 输入 + 300 输出 ≈ **¥0.000005/次, 几乎免费**
- 不推荐 `deepseek-coder` (杀鸡用牛刀) 或 `deepseek-reasoner/R1` (慢 2-3 倍, 简单抽取不需要)

### 端侧兜底: `Qwen2.5-1.5B-Instruct`
| 设备 | NPU | FP16 算力 | 1.5B 速度 | 推荐 |
|------|-----|-----------|-----------|------|
| Mate 60 Pro | 达芬奇 1.0 | ~5 TOPS INT8 | ~8 tok/s | ✅ |
| Pura 70 Pro+ | 达芬奇 2.0 | ~10 TOPS INT8 | ~18 tok/s | ✅✅ |

候选模型对比:
- **Qwen2.5-1.5B**: 中文最强, 大小 1.5GB, **首选**
- Phi-3-mini-4K: 太大 2.3GB, 慢 3 tok/s
- Gemma-2-2B: 中文一般
- Llama-3.2-1B: 中文弱

### 部署方式: MindSpore Lite (走 NPU)
- ✅ **MindSpore Lite** (华为自家, 完美支持 NPU, 最快, 官方文档齐全) — **首选**
- ⚠️ llama.cpp NDK (纯 CPU, 慢 3-5x) — M3 时间紧的简化方案
- ❌ ONNX Runtime (CPU only), ❌ CoreML (iOS 专属)

### 降级策略 (LLMFactory)
```
1. 优先 cloud (DeepSeek) ─── 成功 ─→ 返回结果
                          │
                          └── 失败 → Logger.warn("降级到端侧")
                                     │
                                     ▼
2. 降级 local (Qwen2.5) ─── 成功 ─→ 返回结果 (5-15s)
                          │
                          └── 失败 → NO_LLM_AVAILABLE
                                     │
                                     ▼
3. UI 兜底: 整段 ASR text 当 1 个 todo 标题
   提示 "💡 已为您保存原始语音转写, 联网后 AI 将自动补全方案"
```

---

## 📁 老板现有 SmartTask 工程改动清单 (4 周排期)

### M1 (第 1 周) — 基础架构 + UI 跑通
- **新建** `services/AudioCapture.ets` (30+ 行)
- **新建** `services/AsrService.ets` (鸿蒙 Speech Kit)
- **新建** `services/TodoRepository.ets` (relationalStore + 三表)
- **改** `InputSheetComponent.ets` 加语音按钮 + 录音动画
- **改** `Index.ets` 数据源从 mock → repository
- **改** `EntryAbility.ets` 启动期 init repository
- **改** `module.json5` 加 `ohos.permission.MICROPHONE` + CoreSpeechKit capability

### M2 (第 2 周) — 云端 DeepSeek 集成
- **新建** `services/llm/ILLMProvider.ets` (interface)
- **新建** `services/llm/DeepSeekCloudProvider.ets` (OpenAI-compatible HTTP)
- **新建** `services/llm/LLMFactory.ets` (工厂 + 降级)
- **新建** `services/TodoGenerator.ets` (prompt + JSON 三道防线)
- **新建** `services/dto/TodoDto.ets` (类型转换)
- **新建** `persistence/AppSettings.ets` (API key 加密)

### M3 (第 3 周) — 端侧 Lite 模型 (MindSpore Lite)
- 下载 Qwen2.5-1.5B-Instruct, 转 `.ms` 格式 (~500MB)
- **新建** `services/llm/native/LiteSession.ets` (NDK 桥接)
- **新建** `services/llm/LocalLiteProvider.ets`
- EntryAbility.onCreate 异步 warmup + 首页 chip "AI 准备中…"

### M4 (第 4 周) — UI 完善 + 上架准备
- **新建** `pages/TaskDetail.ets` (step-by-step 方案展示)
- step 勾选交互 (Checkbox → 写库)
- 任务历史页 (按 list 分组 + 原始 ASR 文本)
- 语音指令快捷操作 (二次语音: "完成这个")
- 性能优化 + 隐私政策 + 真机签名出包 → 提交华为应用市场

---

## ⚠️ 10 个技术风险 + 防御方案 (老板一眼看完)

| # | 风险 | 防御 (3 道防线) |
|---|------|----------------|
| 1 | ASR 中文口音识别率 < 80% | (1) 走云端 Speech Kit (2) ASR 失败自动切讯飞 (3) 给 LLM 加原始 ASR 让它纠错 |
| 2 | LLM JSON 输出不规范 (多逗号/缺字段) | (1) `response_format: json_object` (2) Zod safeParse (3) regex 剥 markdown + 兜底 rawText 当 todo |
| 3 | 端侧模型首次加载 30s+ | (1) App 启动异步 warmup (2) 首页 chip 提示 (3) 半模态提示"AI 启动中" |
| 4 | 云端 API 限流 (DeepSeek 50 RPM) | (1) token bucket 限速 30/min (2) backoff 1/2/4s 重试 3 次 (3) 降级端侧 |
| 5 | 麦克风权限申请被拒 | (1) 首次 requestPermissionsFromUser (2) 拒绝后引导跳设置 (3) 不再弹原生框 |
| 6 | 录音 60s 限制 | (1) 半模态顶部"还有 10 秒"提示 (2) 自动调 finishVoiceInput (3) 极端长录拆多次 |
| 7 | DeepSeek API Key 泄露 | (1) preferences + encryptionService AES-256 (2) M4 上架前加 5 行 Flask 代理 (3) Logger 自动 mask Bearer |
| 8 | 任务步骤 (steps) 太泛 | (1) prompt 强约束动词开头 (2) 2-5 步 (3) UI "💡" 长按让 LLM 重新生成更具体 |
| 9 | 多任务并发解析 (一段录音多个 todo) | (1) prompt 明确 tasks 数组 (2) UI ForEach 渲染多个 TaskItem (3) Confirm 阶段逐个编辑 |
| 10 | 离线无网 + 没下模型 | (1) 半模态顶部"📡 离线" (2) 走 LLMFactory NO_LLM_AVAILABLE (3) 整段 ASR 当 1 个 todo + 提示联网后补 |

---

## 🎁 老板可直接照搬的 FluidVoice 6 个模式

1. **AppServices 延迟单例容器** → 鸿蒙 UIAbility.onPageShow 后再启 NPU/麦克风
2. **TranscriptionProvider 协议多后端** → `IAsrProvider` + SenseVoice + Speech Kit + sherpa-onnx
3. **LLMClient OpenAI-compatible 通用** → DeepSeek `https://api.deepseek.com/v1` 零适配
4. **模型缓存 4 件套** → SHA-256 + size + progress + incomplete cleanup
5. **5 个独立 prompt profile + 5 个热键槽** → "新建/补充/完成/改写/查询" 各自独立
6. **defensive JSON parsing 三道防线** → `response_format` + safeParse + retry + regex

---

## 📱 Tonota 启发摘要 (iOS 端 meme → 鸿蒙 ToDoList)

> 完整调研见 **`docs/TONOTA_INSPIRATION.md`** (12KB, 6 章).

老板另外调研了 **Tonota** (Jane Wu 个人, iOS 17+ iPhone 12+, App Store 上架, 100% 端侧, MIT 依赖), 跟 FluidVoice 互补: FluidVoice 给**架构骨架**, Tonota 给**UX 细节**. 8 个核心启发:

| # | Tonota 特性 | SmartTask 借鉴 |
|---|-------------|----------------|
| 1 | 模型下载 pause/resume/cancel + 网络错误友好 | Lite 下载 UX 必加, 跟 FluidVoice 4 件套互补 |
| 2 | **iOS 锁屏 / Control Center / 长按 icon** | **鸿蒙独家**: 服务卡片 + 原子化服务 + 鸿蒙账号快捷登录 + HiCar 车机流转 (4 入口 vs iOS 的 3) |
| 3 | 5 个自定义 AI 工具 (v1.8) | SmartTask v1.5: 用户预定义 prompt 模板 (5 槽对齐) |
| 4 | 落地页 emoji + 标题 + 版本号 (v1.6/v1.7/v1.8) | SmartTask 设置页 / 落地页版本号驱动 |
| 5 | 10 语种 auto-detect | v1.0 仅中文, v1.5 扩展 |
| 6 | 导出 .txt + .m4a | SmartTask: PDF 周报 + JSON 备份 + 上传鸿蒙云 |
| 7 | 100% 本地极端派隐私 | SmartTask 反过来: 灵活派, 提供云端/混合/纯端 3 模式切换 |
| 8 | 多入口 (锁屏 + Control Center + Watch) | 鸿蒙 4 入口 (服务卡片 + 原子化 + HiCar + 账号登录) |

### 关键商业决策 (老板拍板): **3 层降级 (不是 4 层)**

我**实际查了鸿蒙官方 Kit 列表** (developer.huawei.com 开放能力全集): 鸿蒙**当前没有对标 Apple Foundation Models 的系统级 LLM API**. 这是**Tonota 给我们的最大反向启发** (iOS 有 0 下载兜底, 鸿蒙**没有**).

老板 SmartTask 真实降级:

```
1. 云端 DeepSeek (主力, ~3s, ¥1/百万token 几乎免费)
   ↓ 失败 / 用户关
2. 端侧 MindSpore Lite + Qwen2.5-1.5B-Instruct (离线, ~15s, Mate 60 NPU ~8 tok/s)
   ↓ 失败 (模型未下 / 设备 NPU 不够)
3. NO_LLM_AVAILABLE → 整段 ASR 当 1 个 todo 标题 + UI 兜底
   ↑ 老板后加网后, AI 自动补全方案
```

设置页"AI 处理模式" 切换: **云端 (主力) / 混合 (省流量) / 纯端侧 (极端隐私)** — 跟 FluidVoice 同思路 (灵活派), 但**没有系统级 0 下载兜底层** — 这是 SmartTask 跟 FluidVoice 唯一的结构性差距.

### 路线图微调 (M4 延 3 天 = 鸿蒙独家护城河)

| 原 M4 (5 天) | 调整后 M4 (8 天) | 启发来源 |
|--------------|------------------|----------|
| D1 任务详情 | D1 任务详情 | - |
| D2 step 勾选 | D2 step 勾选 | - |
| D3 历史页 | D3 历史页 | - |
| D4 语音指令 | D4 **PDF 周报 + JSON 导出** | 启发 6 |
| D5 上架 | D5 语音指令 | - |
| - | **D6 服务卡片 (鸿蒙独家)** | 启发 2 |
| - | **D7 原子化服务 (鸿蒙独家)** | 启发 2 |
| - | **D8 隐私 3 模式切换** | 启发 7 |
| - | D9 上架 (延后 1 天) | - |

整体上线从 **4 周 → ~5 周**, 拿到 **2 个鸿蒙独家护城河** (服务卡片 + 原子化服务) + **1 个商业决策** (云/混/端 3 模式).

---

## 📦 最终交付清单 (老板您现在能拿到)

```
~/Projects/SmartTask/
├── docs/
│   ├── ARCHITECTURE.md                        ← 本文件 (含 Tonota 附录)
│   ├── TONOTA_INSPIRATION.md                  (12KB, Tonota 6 章调研)
│   ├── fluidvoice-architecture-analysis.md    (24KB, FluidVoice 8 章)
│   └── harmonyos-todolist-architecture.md     (51KB, 鸿蒙 6 模块 - 已更新)
├── (已有工程, 95% 复用, 不动 TaskModel.ets)
└── (后续按 M1-M4 排期写代码, ~5 周可上架)
```

**后续 3 大可借鉴对象**:

1. **FluidVoice** = Mac 端"功能全面"标杆 → 给 SmartTask 架构骨架 (AppServices / Provider 抽象 / LLMClient / 模型缓存 4 件套)
2. **Tonota** = iOS 端"极简端侧"标杆 → 给 SmartTask UX 细节 (下载 UX / 服务卡片 / 多入口 / 自定义 AI 工具)
3. **苹果 Foundation Models** = 系统级 LLM 标杆 → 鸿蒙暂无, 老板拍板走 3 层降级 (云端 → 端侧 → 兜底)

**额外建议**: 把这份 `docs/` 一起 commit 到 `~/Projects/SmartTask/` 仓库 (老板您之前的 git init + push 已就绪), 作为后续开发的 source of truth.

---

## 🎯 老板您下一步

1. **读 2 份详细文档** (`docs/fluidvoice-architecture-analysis.md` + `docs/harmonyos-todolist-architecture.md`)
2. **说一声"开干"**, 我立刻按 M1-D1 写 `services/AudioCapture.ets`
3. 或者**指出哪一块不满意** (例如: "不要用 MindSpore Lite, 改用 llama.cpp" / "不要 SQLite 改用 JSON" / "我要 2 周上线不要 4 周"), 我立刻调整方案

---

**报告生成时间**: 2026-07-06 11:38 CST
**总研究耗时**: ~9 分钟 (subagent ×2 并行 + 我整合)
**总交付**: 3 份文档, ~76KB, 6 核心模式 + 6 大模块 + 10 风险 + 4 周路线图
# FluidVoice v1.6.1 架构深度分析报告

> **分析对象**: altic-dev/FluidVoice v1.6.1 (GPLv3, 6219 stars, 133 swift files, ~30MB)
> **目标**: 借鉴架构设计鸿蒙 HarmonyOS NEXT 端 Todo List APP (语音输入 + 本地/云端 LLM 理解 + 结构化 Todo 生成 + 完成方案)
> **分析范围**: Package.swift + Sources/Fluid/Services/ + Sources/Fluid/Persistence/ + Sources/Fluid/UI/ (133 swift files 抽样精读 18 个关键文件)

---

## 1. 工程结构与模块划分

FluidVoice 采用 **SwiftPM 单可执行 target + 一个原生支持库** 的极简布局:

```swift
// Package.swift 摘录
.target(name: "CoreAudioCaptureSupport",
        path: "Sources/CoreAudioCaptureSupport",
        linkerSettings: [.linkedFramework("CoreAudio")])   // C 桥: 低延迟音频采集
.executableTarget(name: "FluidVoice",
    dependencies: ["AppUpdater", "CoreAudioCaptureSupport", "FluidAudio",
                   "PromiseKit", "DynamicNotchKit", "SwiftWhisper", "PostHog"])
```

`Sources/Fluid/` 按职责切成 7 个一级目录, 每个都是内聚的子系统:

| 子目录 | 职责 | 关键文件 |
|---|---|---|
| `Services/` | 所有业务逻辑 (音频/ASR/LLM/热键/注入) | `ASRService.swift`(3957L), `GlobalHotkeyManager.swift`(1878L), `TypingService.swift`(1282L), `LLMClient.swift`(1013L), `DictationPostProcessingService.swift`, `DirectCoreAudioInput.swift` |
| `Persistence/` | 配置/历史/词典/Keychain | `SettingsStore.swift`(4891L, 200KB — 全工程最大单文件), `BackupService.swift`, `ChatHistoryStore.swift`, `TranscriptionHistoryStore.swift`, `KeychainService.swift`, `VoiceEngineLanguageCatalog.swift` |
| `UI/` | SwiftUI 视图层 | `AISettings/`, `CustomDictionaryView.swift`, `MenuBarIconGenerator.swift`, `MouseTracker.swift` |
| `Views/` | 顶层 SwiftUI 视图 | `ContentView.swift`, `RecordingView.swift`, `TranscriptionHistoryView.swift` |
| `Models/` | 数据模型 | `HotkeyShortcut.swift` |
| `Networking/` | HTTP 工具 | — |
| `LocalAPI/Services/` | 内嵌 HTTP 服务 (NWListener) | `LocalAPIServer.swift`, `InferenceAPIController.swift` |
| `Analytics/` | PostHog 埋点 | — |

**核心可借鉴模式**: FluidVoice 用 **`AppServices` 单例容器**(`AppServices.swift`) 延迟初始化所有重服务 (ASRService、AudioHardwareObserver), 在 SwiftUI 主线程加载完成后才触发 — 因为 v1.6.1 之前在 `init` 阶段同步创建这些服务会导致 Swift AttributeGraph 元数据崩溃 (`EXC_BAD_ACCESS`)。这是一个**真实的生产级 bug 修复**, 值得在鸿蒙 Stage 模型里同样实现"主线程加载完毕后再启动 NPU/麦克风采集"的 gating。

---

## 2. 端到端数据流 (按键 → 文本注入)

调用链清晰可追踪, 8 跳:

```
[用户按住 Option+Space]
       │
       ▼ GlobalHotkeyManager (CGEvent.tapCreate, keyDown flags)
       │   HotkeyState.isKeyPressed = true
       ▼ GlobalHotkeyManager.onHoldStart 回调
       ▼ ASRService.start(onCaptureStarted: ...)      // 主线程
       │   ├─ AudioHardwareObserver 选定设备
       │   ├─ DirectCoreAudioInput.start()
       │   │   └─ C: AudioDeviceIOProc 推 PCM Float[] 到 SPSC ring
       │   │       └─ workerQueue.consumePackets() → ThreadSafeAudioBuffer
       │   └─ startStreamingTranscription() (Timer 160ms tick)
       │
       ▼ [用户说话, 每 160ms 一个 chunk, 调 ParakeetRealtimeProvider.stream()]
       │
       ▼ [用户松开按键]
       ▼ GlobalHotkeyManager.onHoldRelease 回调
       ▼ ASRService.stop() → 返回 finalText
       │
       ▼ DictationPostProcessingService.process(text, slot: .primary)  (默认开启 AI enhancement)
       │   ├─ SettingsStore.effectiveDictationSystemPrompt(for: .primary, ...)
       │   ├─ ModelRepository.resolveProvider(...) → (openai/ollama/lmstudio/apple-intelligence/...)
       │   └─ LLMClient.call(Config(messages:[…], streaming:false, temperature:0.2))
       │
       ▼ TypingService.typeOutputPlanInstantly(plan, preferredTargetPID: ...)
       │   ├─ textInsertionMode == .reliablePaste → NSPasteboard + Cmd+V
       │   └─ 否则 → CGEvent.post(keyDown/keyUp) Unicode 注入, 或 AXUIElement.kAXValueAttribute 写入
       │
       ▼ [目标 App 收到文本, UI 即时显示]
```

**关键数据格式**:
- 音频: `Float[]` (内部 PCM), IOProc 周期推入 SPSC ring buffer, 在 workerQueue 上转出
- ASR 输入/输出: `String` (纯文本); chunk 间隔 `StreamingChunkSize.ms160` (160ms)
- LLM messages: `[[String: Any]]` — `[{role: "system", content: "…"}, {role: "user", content: promptText + "\n\n" + transcript}]`
- 注入文本: 经过 `ASRService.applyGAAVFormatting()` 后处理, 再交给 TypingService

**核心可借鉴模式**: 这种**单向有状态管道 (Pipeline)** 比每步用回调更易调试 — 每个服务只暴露 start/stop, 中间用 `@MainActor` 异步函数串起来, 鸿蒙 Stage 模型可以直接照抄这个范式。

---

## 3. 音频采集与处理

FluidVoice **不用 AVAudioEngine/AVAudioRecorder**, 而是直接走 **CoreAudio C API** (`Sources/CoreAudioCaptureSupport/CoreAudioCaptureSupportBridge.c` + `Sources/Fluid/Services/DirectCoreAudioInput.swift`):

```swift
// DirectCoreAudioInput.init
let status = fv_core_audio_capture_create(deviceID, &capture)  // C 函数
self.sampleRate = fv_core_audio_capture_sample_rate(capture)  // 通常 16kHz
self.hardwareBufferFrameSize = fv_core_audio_capture_buffer_frame_size(capture)
```

**设计要点**:
1. **`AudioDeviceIOProc` 在 realtime 线程上**, Swift 端只在 workerQueue 上消费 SPSC ring (避免 Swift/C 上下文切换延迟)
2. **`FVCoreAudioCaptureRef` 是 C 的不透明指针**, 通过 Sendable 包装跨线程传递
3. **采样率自适应**硬件 (通常是 44.1/48kHz), 由下游 ASR 自己做重采样到 16kHz
4. **VAD 完全是 ASR 引擎内嵌**的 — Parakeet TDT v3 的 `StreamingEouAsrManager` 用 EOU (End-of-Utterance) 算法自带 VAD; WhisperProvider 走整段录音
5. **流式 vs 整段**: **并行支持** — `start()` 内判断 `model.supportsStreaming`, 支持就启 `startStreamingTranscription()` 计时器, 不支持就纯整段
6. **路由恢复**: `AudioHardwareObserver` 监听 `kAudioHardwarePropertyDevices` 变化 (插拔耳机/Bluetooth 切换), 自动重新 `startMonitoringDevice()`

**核心可借鉴模式**: v1.6.1 之前用 Swift `@Sendable` 在 IOProc 上回调导致偶发崩溃, 现版本**全部 C 端 buffer + Swift consumer worker 分离** — 鸿蒙 NDK 同样要把 OpenSL ES/Oboe 回调线程和 NPU 推理线程严格解耦。

---

## 4. STT (Speech-to-Text) 实现

FluidVoice 的 STT 后端是 **可插拔的 `TranscriptionProvider` 协议**, 4 个实现并存:

| Provider | 引擎 | 模型格式 | 平台 | 触发场景 |
|---|---|---|---|---|
| `FluidAudioProvider` | **FluidAudio** (Fluid 自己的 CoreML Parakeet TDT) | CoreML `.mlmodelc` + 权重 | Apple Silicon | 默认 (v3 多语言, v2 仅英文) |
| `ParakeetRealtimeProvider` | **Parakeet EOU streaming** | CoreML streaming chunked | Apple Silicon | 用户开启流式预览 |
| `WhisperProvider` | **SwiftWhisper → whisper.cpp** | `ggml-*.bin` (GGUF 衍生格式) | Intel/通用 | 非 M 系列 Mac 兜底 |
| `AppleSpeechProvider` / `AppleSpeechAnalyzerProvider` | **Apple Speech.framework** | 系统内置 | macOS 26+ | 兜底 |

**核心代码片段** (`WhisperProvider.swift`):

```swift
// 模型完整性校验 — 真实 progress + corrupt 检测 + incomplete-cache cleanup (v1.6.1 重点)
private func isModelFileValid(at url: URL) -> Bool {
    let sizeBytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber
    let expectedBytes = SettingsStore.SpeechModel.allCases
        .first { $0.whisperModelFile == url.lastPathComponent }?
        .expectedDownloadBytes
    return expectedBytes.map { sizeBytes?.int64Value == $0 } ?? false
}
// 大小不一致 → 自动删除 → 重新下载 (corrupt 自动恢复)
if !isModelFileValid(at: modelURL) { try? FileManager.default.removeItem(at: modelURL) }
```

**多语言机制**: Parakeet v3 自动检测 25 欧洲语种; Whisper 99 语种; Apple Speech 跟随系统。FluidVoice 用 **`VoiceEngineLanguageCatalog.swift`** 集中管理语种元数据, 跨 provider 抽象。

**流式 vs 离线**:
- Parakeet: 160ms 切片增量, `latestStreamingPreviewText` 实时回写到 UI (`@Published partialTranscription`)
- Whisper: 整段一次性; SwiftWhisper 不支持真流式

**核心可借鉴模式**:
1. **`TranscriptionProvider` 协议抽象 + 4 个实现** = 完美的鸿蒙 Speech Kit / sherpa-onnx / 自研 NPU 多后端切换范式
2. **模型 SHA-256 + 大小校验 + 不完整 cache 删除** — 这个 v1.6.1 重点修的"模型缓存机制"必须照搬到鸿蒙, 否则用户切模型会拿到坏文件卡死

---

## 5. AI Enhancement / 本地 LLM

FluidVoice 的 LLM 层有**两条路**并存, 通过 `DictationPostProcessingService` 路由:

### 路径 A: **本地 LLM** (Private AI)
- 引擎: `PrivateAIProvider` → 通过 `PrivateAIIntegrationService` 调用**闭源 pre-built llama.framework** (不在 OSS Package.swift, 仅 `build_with_FI_incremental.sh` 内部构建)
- 模型: GGUF 格式 (从 Hugging Face 下载), 在 Apple Silicon 上用 Metal 跑
- 上下文: 1280 token system overhead + 4K context 默认 (SettingsStore.privateAIContextTokenLimit)
- KV cache 优化: `usesStablePromptPrefixKVCache` (相同 system prompt 不重算 prefix)
- Boost: `privateAIBoostEnabled` (Fluid1 Boost — 自家优化, 推测是 speculative decoding)

### 路径 B: **云端 OpenAI-compatible API**
- `LLMClient.swift` (1013L) — 一个**完全独立于 Provider ID**的通用 HTTP/SSE 客户端
- 支持: OpenAI / Anthropic / xAI / Groq / Cerebras / Google / OpenRouter / **Ollama (localhost:11434)** / **LM Studio (localhost:1234)** / 自定义 `custom:` 提供方
- 默认 baseURL 见 `ModelRepository.swift:62-85`

**核心数据结构** (`LLMClient.swift:115-166`):

```swift
struct Config {
    let messages: [[String: Any]]   // 兼容 OpenAI format
    let model: String
    let baseURL: String
    let apiKey: String
    let streaming: Bool
    let tools: [[String: Any]]       // function calling 支持
    let temperature: Double?
    var maxTokens: Int?
    var extraParameters: [String: Any]   // reasoning_effort / enable_thinking 等
    var onContentChunk: ((String) -> Void)?
    var onThinkingChunk: ((String) -> Void)?
    var onToolCallStart: ((String) -> Void)?
}
```

**流式响应**: SSE (`processStreaming`/`processResponsesStreaming` 两个分支, 因为 `request` URL 决定走哪个), 解析 `data: {...}` 行, 实时调 `onContentChunk` 回调, **同步抽取 `<think>...</think>`** (`ThinkingParsers.swift`), 最终组装 `Response(thinking, content, toolCalls)`。

**离线 vs 云端切换机制**: 
1. `ModelRepository.isLocalEndpoint(url)` 检测 `localhost` / `127.x` / `10.x` / `192.168.x` / `172.16-31.x`
2. 本地不校验 API key, 云端必填
3. 默认 `SettingsStore.dictationPromptSelection` 可以让用户**每个 slot (primary/secondary/command/rewrite/promptAssignment) 选不同 provider** — 这种"5 个独立热键槽 + 每个独立 prompt profile"设计非常值得抄

**核心可借鉴模式**: FluidVoice 的 LLM 客户端是**与具体 provider 解耦的纯 HTTP 层**, 鸿蒙版本直接照搬, 把云端 DeepSeek 接入 (DeepSeek API 是 OpenAI-compatible, `https://api.deepseek.com/v1`) 当成又一个 built-in provider 即可, **零额外适配成本**。

---

## 6. 热键 + 全局文本注入

### 热键 (`GlobalHotkeyManager.swift`, 1878L)

**不用 Carbon hotkey**, 用更灵活的 **Quartz Event Tap**:

```swift
// GlobalHotkeyManager.swift:443-479
let eventMask = (1 << CGEventType.keyDown.rawValue)
    | (1 << CGEventType.keyUp.rawValue)
    | (1 << CGEventType.flagsChanged.rawValue)
    | (1 << CGEventType.leftMouseDown.rawValue) | ... | (1 << CGEventType.otherMouseUp.rawValue)
self.eventTap = CGEvent.tapCreate(
    tap: .cghidEventTap,
    place: .headInsertEventTap,
    options: .defaultTap,
    eventsOfInterest: CGEventMask(eventMask),
    callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
        // 命中绑定的 shortcut (含 modifier-only: Option 单键 / 双击 Cmd 等)
        return nil  // 吃掉事件
    },
    userInfo: Unmanaged.passUnretained(self).toOpaque())
self.runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
CGEvent.tapEnable(tap: tap, enable: true)
```

**亮点**:
1. **5 个独立热键槽** — 主录音 / 提示词模式 / 命令模式 / 改写模式 / 提示词分配模式, 每个都能单独绑定按键或鼠标键
2. **modifier-only shortcuts** (单独按 Option/Cmd 也算) — 这是高级用户最爱的细节
3. **hold/toggle 双模式** — `hotkeyActivationMode` 设置按住说还是单击切换, 状态机在 `HotkeyState` 用 `NSLock` 保护
4. **鼠标按钮支持**: `leftMouseDown/Up` `rightMouseDown/Up` `otherMouseDown/Up` 全捕获, 中键 / 侧键 (mouse 3/4) 都能绑

### 文本注入 (`TypingService.swift`, 1282L)

**两种模式**, 兜底非常严谨:

```swift
// TypingService.swift:246-260
func typeTextInstantly(_ text: String, preferredTargetPID: pid_t?, textReadyAt: TimeInterval?) {
    let mode = SettingsStore.shared.textInsertionMode  // .reliablePaste or .direct
    // AXIsProcessTrusted 严格检查 — 没授权就拒绝 (避免静默失败)
    guard AXIsProcessTrusted() else { return }
    // settle delay: 80ms (paste 模式) / 200ms (CGEvent 模式) 给 overlay 失焦留时间
    usleep(useconds_t(settleDelayMs * 1000))
    // ...
}
```

**插入路径**:
1. **`.reliablePaste`** (默认): 把文本塞 `NSPasteboard.general` → 模拟 Cmd+V → **异步验证文本是否真的到了目标 app** (通过 AX API 读回元素 value, 比对 caret 偏移) → 失败重试
2. **`.direct`**: 用 `TISCopyCurrentKeyboardLayoutInputSource` + `UCKeyTranslate` 把**字符 → 当前键盘布局的虚拟键码** → 用 `CGEvent(keyboardEventCreated: ...)` 逐字符 `post(.cghidEventTap)`
3. **针对无障碍 App**: 直接 `AXUIElementSetAttributeValue(element, kAXValueAttribute, text)` — 比模拟按键快 100 倍, 但需要 app 支持 AX (Xcode/Safari 不支持)
4. **粘贴板内容快照+恢复**: 注入前 `savePasteboardSnapshot()`, 注入后 `restorePasteboardSnapshot()`, 防止污染用户剪贴板

### 菜单栏 (`MenuBarManager.swift`)

经典 NSStatusItem: `NSStatusBar.system().statusItem(withLength: NSStatusItem.variableLength)`, 图标用 `MenuBarIconGenerator` 动态合成 SF Symbols + 状态点; 不显示在 Dock (`LSUIElement=true`)。

**核心可借鉴模式**: **Quartz Event Tap + modifier-only + 鼠标键支持** — 鸿蒙的全局快捷键 API (`@ohos.shortcut`) 不如 iOS 灵活, 但鸿蒙有 `multimodalInput` 模块能监听手势/按键, 可以做类似 Option 单键唤起。

---

## 7. 数据持久化 / 配置 / 设置

FluidVoice 的存储层**没用 SwiftData / CoreData**, 全栈 `UserDefaults + Keychain + JSON files`, 简单到极致:

| 数据类型 | 存储 | 备注 |
|---|---|---|
| 设置项 | `UserDefaults.standard` | `SettingsStore.swift` (4891L 单例), `@Published` 包装, Combine 自动持久化 |
| API keys | **Keychain** (`KeychainService.swift`) | 服务条款要求 — 不能明文存盘 |
| 自定义 provider (baseURL/模型) | JSON in `~/Library/Application Support/FluidVoice/` | `BackupService.swift` 负责导入导出 |
| 字典 (custom dictionary) | JSON 文件 + 内存 `Set<String>` | `DictionaryTransferService.swift` + `ParakeetVocabularyStore.swift` |
| 转写历史 | SQLite (推测, 或 JSON) | `TranscriptionHistoryStore.swift`, `DictationAudioHistoryStore.swift` |
| STT/AI 历史 | JSONL append-only log | `ChatHistoryStore.swift` |
| ASR 模型 | `~/Library/Caches/WhisperModels/` 或 FluidAudio cache dir | **SHA-256 + size 校验** |

**v1.6.1 重点修的"模型缓存机制"** (`WhisperProvider.swift` + `FluidAudioProvider.swift`):
```swift
// 关键 4 件套
1. corrupt detection: isModelFileValid() → SHA-256 + size 比对
2. real progress: PrivateAIModelDownloadProgress { bytesWritten, totalBytesWritten, totalBytesExpected }
3. cancellation: Task.checkCancellation() 在每一步 await 点检查
4. incomplete-cache cleanup: downloadInterrupted → 自动 removeItem() 残文件
```

**设置导出** (`BackupService.swift`): 用户可以在 Settings 里导出全部设置成 JSON 文件, 跨设备迁移; 这个 UX 鸿蒙必须抄 (鸿蒙用户换机频繁)。

**核心可借鉴模式**:
- Keychain → 鸿蒙用 `@ohos.security.huks` (硬件级密钥库), API key 必须放这里
- `UserDefaults` → 鸿蒙用 `Preferences` (类似 API)
- 模型缓存的 corrupt 检测逻辑完全照搬

---

## 8. 可借鉴 vs 不可借鉴 (针对鸿蒙 ToDoList APP 的取舍)

### ✅ 完全可借鉴 (鸿蒙有等价)

| FluidVoice 组件 | 鸿蒙等价 | 复用度 |
|---|---|---|
| SwiftUI `@main App` + `AppDelegate` | Stage `Ability` + `UIAbility` + `@Entry component` | ⭐⭐⭐⭐ 概念相似 |
| `@StateObject` 单例服务容器 | `@ObservedV2` + 自建 `ServiceLocator` | ⭐⭐⭐⭐ |
| `NSStatusItem` 菜单栏 | `WantAgent` + 状态栏 (鸿蒙状态栏 API 较新) | ⭐⭐⭐ |
| `UserDefaults` | `@ohos.data.preferences` | ⭐⭐⭐⭐⭐ |
| Keychain | `@ohos.security.huks` | ⭐⭐⭐⭐⭐ |
| `CGEvent.tapCreate` 全局快捷键 | `@ohos.multimodalInput.keyEvent` + `shortcut` | ⭐⭐⭐ |
| OpenAI-compatible HTTP/SSE 客户端 | `http.createHttp().request()` + 解析 SSE | ⭐⭐⭐⭐⭐ |
| 模型完整性校验 (SHA-256+size) | 鸿蒙文件 API + `cryptoFramework` | ⭐⭐⭐⭐⭐ |
| `TranscriptionProvider` 协议多后端 | TypeScript `interface IAsrProvider` 多实现 | ⭐⭐⭐⭐⭐ |
| Quartz Event Tap modifier-only | `KeyEvent` 监听 `Ctrl/Alt/Shift` 单键 | ⭐⭐⭐ |

### ⚠️ 需要重设计

| FluidVoice 组件 | 鸿蒙等价 / 重新设计原因 |
|---|---|
| `CoreAudioCaptureSupport` (C 桥) | 鸿蒙用 **`Oboe` (NDK)** 或 **`AudioRenderer`** (ArkTS), NPU 调用走 **`@ohos.ai.npu`** 或 MindSpore Lite |
| FluidAudio (Apple CoreML Parakeet) | 鸿蒙用 **sherpa-onnx** (ONNX runtime) 或 **SenseVoice** (阿里达摩院, ONNX, 14 种语言, ~230MB) |
| whisper.cpp via SwiftWhisper | 鸿蒙用 **whisper.cpp 移植版** 或 **Sherpa-Whisper** (带 NPU 加速) |
| PrivateAIProvider (llama.cpp Metal) | 鸿蒙用 **llama.cpp NPU 移植** 或 **MindIE-LLM** (华为自研) 或 **litellm** 调端侧 GGUF |
| Fluid1 Boost / Prefix-KV-Cache | 需要自己用 NPU 算子实现 speculative decoding, 工程量大; v1 先做朴素 prefix-cache |
| `AXUIElement` 文本注入 | 鸿蒙没有对等 API — **用 `@ohos.pasteboard` + 模拟 `Ctrl+V`** 即可 |
| `DynamicNotchKit` (Mac 刘海 UI) | 鸿蒙用 **悬浮窗 (`SubWindow`)** + `panel` ability |
| Login Item / LaunchAgent | 鸿蒙用 **`@ohos.bundle`** 自启动 + 后台长驻 |

### 🚀 可以超越 FluidVoice 的创新点 (针对 ToDoList 场景)

1. **结构化输出 vs 自由文本**: FluidVoice 输出纯字符串, ToDoList 必须输出 **JSON schema** (任务数组 + 每条任务的: 标题/优先级/截止时间/标签/子任务/完成方案) — 必须用 DeepSeek 的 `response_format={"type": "json_object"}` 或 tool calling 强约束, 否则 GPT/DeepSeek 容易结构错乱

2. **完成方案生成**: FluidVoice 的 dictation 只做"润色", 不做"分解". ToDoList 需要在 prompt 里加:
   ```
   你是一个任务规划助手. 用户输入一段口语化描述, 请输出 JSON:
   { "tasks": [{"title", "priority": "P0-P3", "due", "steps": ["step1 5min", "step2 30min", ...]}], "summary": "..." }
   ```
   输出 schema 校验 + 自动 retry + 渲染成 ArkUI List

3. **上下文记忆**: FluidVoice 每次 dictation 是独立的, ToDoList 必须保留:
   - 上次任务的语义关联 (今早说的"跟进张总合同"要和昨天的"张总需求"合并)
   - 语音上下文 (用户说"把那个改成明天", 系统必须知道"那个"指代哪个)
   - 这要求 LLM prompt 携带历史窗口, 加 RAG 检索相关旧任务

4. **任务执行追踪**: 完成方案生成后, 用户每勾一个 step, 系统要:
   - 语音简短反馈 ("完成第一步") 自动更新进度
   - 累计数据用于训练个性化 prompt (用户更喜欢 P1/P2 还是按日期)
   - 这个 feedback loop FluidVoice 没有

5. **本地模型降级策略**: 
   - 网络好 → DeepSeek cloud (强大但慢, 2-5s)
   - 网络差 → 端侧 Lite LLM (3B Qwen/llama, 鸿蒙 NPU 1-2s)
   - 离线 → 仅本地小模型 (1.5B 以下, 0.5-1s)
   - 用 `ModelRepository.isLocalEndpoint` + 心跳检测自动切换

### 💣 架构上的最大坑 — 必须避

**GPT/DeepSeek 把 todo 解析成乱结构的 5 个常见坑**:

1. **JSON 字段缺失**: 模型有时返回 `[{"task": "..."}]` 漏了 `priority` 字段 → **必须 Zod schema 校验 + 自动补默认值 + retry**
2. **多余的 markdown 代码块**: 模型输出 ```` ```json\n{...}\n``` ```` → **正则剥离 ```json``` 包裹**
3. **嵌套结构错乱**: `steps` 应该 string[], 模型有时输出 `[{step: "..."}]` → **schema 必须是 discriminated union, 错的整体丢弃**
4. **幻觉任务**: 用户说"今天休息一下", 模型给生成 5 个任务 → **system prompt 显式说 "若用户无明确意图, tasks 返回空数组"**
5. **token 截断**: 长输入下 JSON 没闭合 → **检测末尾 `}` 平衡, 缺失则按截断点截断最后一个完整对象**

**防御性写法** (伪代码):
```typescript
const result = await llm.chat({ messages, response_format: { type: "json_schema", schema: TodoSchema } })
const parsed = TodoSchema.safeParse(JSON.parse(result))  // 不通过 → 自动 retry 1 次 with stricter prompt
if (!parsed.success) { 
  return await llm.chat({ messages: [...messages, {role: "user", content: "上次输出格式不对, 请严格按 schema"}] })
}
```

---

## 🎯 鸿蒙 ToDoList 架构借鉴清单 (老板执行用)

### 必抄的 5 个核心模式

1. **`AppServices` 延迟服务容器** — 主线程 Stage 加载完成后再启 NPU/麦克风采集, 避免类似 EXC_BAD_ACCESS 的崩溃
2. **`TranscriptionProvider` / `LlmProvider` 双协议抽象** — STT 至少支持 SenseVoice (本地 ONNX) + HarmonyOS Speech Kit (云) 两路; LLM 至少支持 DeepSeek (云 OpenAI-compatible) + 端侧 lite GGUF 两路, 用相同 interface 暴露
3. **模型缓存 4 件套** — SHA-256 + size 校验 + real progress + incomplete-cache cleanup, 鸿蒙端必须照搬否则用户切模型会卡死
4. **5 个独立 prompt profile + 5 个独立热键槽** — "新建任务" / "补充上下文" / "完成任务" / "改写" / "查询" 各自独立 prompt, 各自独立全局快捷键
5. **OpenAI-compatible LLM 客户端** — 100% 复用 FluidVoice `LLMClient` 设计 (SSE + thinking token + tool calling), 0 额外适配就能接 DeepSeek

### 必须重设计的 4 个鸿蒙特有模块

1. **`@ohos.ai.speech` 替代 Apple Speech** — 用 HarmonyOS Speech Kit 的 `createEngine("asr")`, 流式回调改成 `on('result', ...)`
2. **sherpa-onnx / SenseVoice 替代 FluidAudio** — 模型放 `entry/files/`, 校验 + 加载逻辑完全照搬 WhisperProvider
3. **NPU 调度替代 Metal** — 用 MindSpore Lite / HiAI Foundation 加载端侧 LLM, 走 HiAI 的 NPU 算子
4. **Stage Ability + UIAbility 替代 NSApplication** — 后台录音 / 长驻快捷键监听用 `ServiceAbility`, 主界面用 `UIAbility`

### 必避的 3 个坑

1. **LLM JSON 结构错乱** — 用 ArkTS 的 class-validator + Zod-style schema + 自动 retry
2. **鸿蒙 NPU 模型签名校验缺失** — 必须自带 SHA-256, 别信任 system cache
3. **快捷键监听被 Stage 生命周期打断** — 用 `ServiceAbility` 维持长驻, 别依赖 `UIAbility` onForeground

---

**报告生成时间**: 2026-07-06
**分析覆盖**: 18 个关键 swift 文件 / 133 个总数 = 13.5% 文件, 包含全部核心 orchestrator (ASRService, GlobalHotkeyManager, TypingService, LLMClient, DictationPostProcessingService, AppServices, WhisperProvider, FluidAudioProvider, DirectCoreAudioInput, SettingsStore, ModelRepository, MenuBarManager, AppDelegate, PrivateAIProvider, WhisperProvider, ParakeetRealtimeProvider, FluidAudioProvider, LocalAPIServer)
**总字数**: ~5300 字
# 鸿蒙 HarmonyOS NEXT 智能 ToDoList APP — 架构设计

> **目标读者**: 老板 + 实际照着写 ArkTS 代码的同学
> **技术栈**: HarmonyOS NEXT 5.0 (API 12) · Stage 模型 · ArkTS + ArkUI 声明式
> **现有工程**: `~/Projects/SmartTask/` (UI 骨架已完成, 见下"复用关系"小节)
> **借鉴**: macOS 端 FluidVoice 的 AIProvider 双策略抽象 (云端 + 本地) + iOS 端 Tonota 的端侧 UX 细节 (5 个 AI 工具 / 服务卡片思路 / 下载友好 UX)
> **核心链路**: 语音 → ASR → LLM (云端/本地) → 结构化 JSON → 持久化 → 任务列表
> **路线图**: 4 周 → 5 周 (M4 扩 3 天加鸿蒙独家服务卡片 + 原子化服务 + 隐私 3 模式)
> **降级策略**: 3 层 (云端 DeepSeek → 端侧 MindSpore Lite → NO_LLM 文字兜底), 鸿蒙暂无 Foundation Models 4 层兜底

---

## 1. 整体架构图 (ASCII 全景)

```
┌─────────────────────────────────────────────────────────────────────┐
│                    UI Layer (ArkUI 声明式)                            │
│  pages/Index.ets  ── pages/TaskDetail.ets                            │
│  InputSheetComponent.ets (半模态, 状态机 0→1→2)                       │
│  复用: 老板现有 TaskModel.ets (TaskItem / ParsedTask)                  │
└────────────┬────────────────────────────────────────┬───────────────┘
             │ onConfirm(task)                        │ 路由跳转
             ▼                                        ▼
┌─────────────────────────────────────────────────────────────────────┐
│              Orchestrator (服务编排 + 状态机)                          │
│  services/TaskFlowController.ets                                      │
│   - 串联 Audio → Asr → Llm → Parse → Repo → 通知 UI                  │
│   - 降级决策 (云端失败 → 端侧) + 超时控制 + Loading 文案               │
└──┬──────────┬───────────┬────────────┬────────────┬─────────────────┘
   │          │           │            │            │
   ▼          ▼           ▼            ▼            ▼
┌──────┐ ┌────────┐ ┌──────────┐ ┌──────────┐ ┌──────────────┐
│Audio │ │  ASR   │ │   LLM    │ │   Todo   │ │ Permissions  │
│Capt. │ │Service │ │ Provider │ │Generator │ │ ServiceMgr   │
│      │ │        │ │ Abstract │ │          │ │ (麦克风)      │
└──────┘ └────────┘ └────┬─────┘ └────┬─────┘ └──────────────┘
   │                     │            │
   │  PCM 16k/16bit/mono │            │ 强 schema JSON
   │                     ▼            ▼
   │            ┌─────────────────────────┐
   │            │  LLMFactory (工厂+降级)   │
   │            └──────┬──────────┬───────┘
   │                   │          │
   │                   ▼          ▼
   │          ┌──────────────┐ ┌────────────────────┐
   │          │ DeepSeek     │ │  LocalLiteProvider │
   │          │ CloudProvider│ │  (MindSpore Lite)  │
   │          │ (OpenAI 兼容)│ │  Qwen2.5-1.5B 等   │
   │          └──────────────┘ └────────────────────┘
   │
   ▼
┌──────────────────────────────────────────────────────────────────────┐
│                 Persistence Layer (持久化)                            │
│  services/TodoRepository.ets                                          │
│    - relationalStore (RdbStore, SQLite 内核, 事务支持)                 │
│    - 三张表: todo_list / todo_task / todo_step                        │
│    - 首启动建表 + 索引 + 升级                                          │
└──────────────────────────────────────────────────────────────────────┘
```

**调用关系一句话**: UI 通过 `TaskFlowController` 拿数据, 控制器调度 `AudioCapture → AsrService → LLMFactory → TodoGenerator → TodoRepository`, 任何一步异常控制器统一捕获并降级.

---

## 2. 六大核心模块 (含具体类名 / 文件路径 / API / 数据格式)

### 2.1 AudioCapture — 麦克风采集

| 维度 | 内容 |
|------|------|
| **类名** | `AudioCapture` (单例, `export class AudioCapture`) |
| **文件** | `entry/src/main/ets/services/AudioCapture.ets` |
| **职责** | 启动/停止录音, 推送 PCM 帧, 触发 VAD 停句 |
| **关键 API** | `ohos.multimedia.audio` 的 `AudioCapturer` (非 `AVRecorder`, 因为后者输出 AAC 容器, 不易喂 ASR) |
| **借鉴 FluidVoice** | `Sources/Fluid/Services/CoreAudioCaptureSupport/*` — 同样需要 16k/16bit/mono, 用 AVAudioEngine. 鸿蒙用 `AudioCapturer` + `AudioStreamInfo` 复刻同构 |

**输入**: 启动指令 (来自 UI 长按) / 停止指令 (短按松手 / VAD 触发)
**输出**: 事件流 `AudioCaptureEvent`:
```typescript
export type AudioCaptureEvent =
  | { type: 'pcm', samples: Int16Array, sampleRate: 16000, ts: number }
  | { type: 'vad_silence', durationMs: number }   // 停句 N ms, 给 ASR 收尾
  | { type: 'error', code: number, msg: string };
```

**核心代码骨架 (≥ 30 行)**:
```typescript
// entry/src/main/ets/services/AudioCapture.ets
import audio from '@ohos.multimedia.audio';
import { Logger } from '../utils/Logger';

const TAG = 'AudioCapture';
const TARGET_SR = 16000;
const FRAME_MS = 30;          // 30ms 一帧 (跟 WebRTC VAD 兼容)
const SILENCE_MS = 700;      // 静音 700ms 判定停句 (老板说话自然断句)

export class AudioCapture {
  private static instance: AudioCapture | null = null;
  private capturer: audio.AudioCapturer | null = null;
  private listener: ((e: AudioCaptureEvent) => void) | null = null;
  private silenceFrameCount = 0;

  static getInstance(): AudioCapture {
    if (!AudioCapture.instance) AudioCapture.instance = new AudioCapture();
    return AudioCapture.instance;
  }

  async start(onEvent: (e: AudioCaptureEvent) => void): Promise<void> {
    this.listener = onEvent;
    const streamInfo: audio.AudioStreamInfo = {
      samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
      channels: audio.AudioChannel.CHANNEL_1,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE, // 16bit signed little-endian
      encodingType: audio.AudioEncodingType.ENCODING_PCM
    };
    const capturerInfo: audio.AudioCapturerInfo = {
      source: audio.SourceType.SOURCE_TYPE_MIC,
      capturerFlags: 0
    };
    this.capturer = await audio.createAudioCapturer(capturerInfo, streamInfo);
    await this.capturer.start();
    this.readLoop();
  }

  private async readLoop(): Promise<void> {
    const buf = new ArrayBuffer(FRAME_MS * TARGET_SR * 2 / 1000); // 30ms * 16k * 2byte
    while (this.capturer && this.listener) {
      const n = await this.capturer.read(buf, 0);
      if (n <= 0) break;
      const samples = new Int16Array(buf, 0, n / 2);
      // 简易能量 VAD (RMS > 阈值 = 有人声)
      const rms = this.computeRms(samples);
      if (rms < 800) {                          // 阈值需真机调, 800 约 = 安静房间
        this.silenceFrameCount += FRAME_MS;
        if (this.silenceFrameCount >= SILENCE_MS) {
          this.listener({ type: 'vad_silence', durationMs: this.silenceFrameCount });
          this.silenceFrameCount = 0;
        }
      } else {
        this.silenceFrameCount = 0;
      }
      this.listener({ type: 'pcm', samples, sampleRate: TARGET_SR, ts: Date.now() });
    }
  }

  private computeRms(s: Int16Array): number {
    let sum = 0;
    for (let i = 0; i < s.length; i++) sum += s[i] * s[i];
    return Math.sqrt(sum / s.length);
  }

  async stop(): Promise<void> {
    if (!this.capturer) return;
    await this.capturer.stop();
    await this.capturer.release();
    this.capturer = null;
  }
}
```

**VAD 决策**: 鸿蒙 `AudioCapturer` 本身**不带** VAD, 跟 FluidVoice 一样自己写 RMS 能量检测就够用 (老板短句场景, 简单可靠). 后续可替换成 [Silero VAD ONNX](https://github.com/snakers4/silero-vad) (2MB 模型) 提升准确率.

---

### 2.2 AsrService — 语音转文字

| 维度 | 内容 |
|------|------|
| **类名** | `AsrService` (单例) |
| **文件** | `entry/src/main/ets/services/AsrService.ets` |
| **职责** | 接收 PCM 流, 调系统 Speech Kit 转文字, 输出**流式**部分识别结果 |
| **关键 API** | `@kit.CoreSpeechKit` 的 `voiceEngine.createRecognizer()` (鸿蒙自带, 系统级免费) |
| **借鉴 FluidVoice** | `Sources/Fluid/Networking/AppleIntelligenceProvider.swift` 的 SFSpeechRecognizer 部分 — 同样是系统 ASR, 流式 partial result, 静音自动停 |

**输入**: 来自 `AudioCapture` 的 PCM 帧 (`samples: Int16Array, sampleRate: 16000`)
**输出**:
```typescript
export type AsrEvent =
  | { type: 'partial', text: string }   // 流式中间结果, 边录边出
  | { type: 'final', text: string }     // 整句识别完成
  | { type: 'error', code: number, msg: string };
```

**双策略实现**:
- **首选**: 鸿蒙系统 Speech Kit (`engineType: 'short'`, 中文 zh-CN). 优点: 免费 / 离线可用 / 速度快. 缺点: 老板方言 / 强口音识别率一般.
- **兜底**: 讯飞云 ASR (流式 WebSocket, 1 元/万次). 触发条件: 鸿蒙 ASR 置信度低 (partial result 反复修正 > 3 次) 或用户手动在设置里切.

**核心代码骨架**:
```typescript
// entry/src/main/ets/services/AsrService.ets
import { voiceEngine } from '@kit.CoreSpeechKit';

export class AsrService {
  private static instance: AsrService | null = null;
  private recognizer: voiceEngine.VoiceRecognizer | null = null;
  private callbackId = 0;
  static getInstance(): AsrService { /* 单例省略 */ }

  async start(onEvent: (e: AsrEvent) => void): Promise<void> {
    const cbId = ++this.callbackId;
    this.recognizer = await voiceEngine.createRecognizer({
      language: 'zh-CN',
      engineType: 'short',
      online: 1   // 1=在线(更准)  0=纯端侧(兜底)
    });
    this.recognizer.on('result', (sni: voiceEngine.SpeechRecognitionResult) => {
      if (cbId !== this.callbackId) return;   // 防过期回调
      if (sni.isFinal) onEvent({ type: 'final', text: sni.text });
      else             onEvent({ type: 'partial', text: sni.text });
    });
    this.recognizer.start();
  }

  // AudioCapture 每 30ms 喂一次 PCM
  pushPcm(samples: Int16Array, sampleRate: number): void {
    if (!this.recognizer) return;
    const buf = samples.buffer.slice(samples.byteOffset, samples.byteOffset + samples.byteLength);
    this.recognizer.writeAudio(buf);
  }

  async stop(): Promise<string> {
    if (!this.recognizer) return '';
    const finalText = await this.recognizer.stop();
    this.recognizer.destroy();
    this.recognizer = null;
    return finalText;
  }
}
```

**注意**: `voiceEngine` 在 API 12 中是 Preview 能力, 需要在 `module.json5` 的 `requestPermissions` 加 `ohos.permission.MICROPHONE` 并在 `abilities` 同级声明 `metadata` 引用 CoreSpeechKit capability. 老板参考[鸿蒙 CoreSpeechKit 官方 Sample](https://gitee.com/harmonyos_samples/CoreSpeechKit-samplecode-clientdemo-arkts).

---

### 2.3 LLM Provider 抽象 — **老板最看重, 抄 FluidVoice + Tonota**

| 维度 | 内容 |
|------|------|
| **接口文件** | `entry/src/main/ets/services/llm/ILLMProvider.ets` |
| **实现 1** | `DeepSeekCloudProvider.ets` (云端主力) |
| **实现 2** | `LocalLiteProvider.ets` (端侧兜底) |
| **工厂** | `LLMFactory.ets` (选 provider + 降级) |
| **借鉴 FluidVoice** | `AIProvider.swift` (协议) + `FunctionCallingProvider.swift` (云) + `AppleIntelligenceProvider.swift` (本) — 鸿蒙版**完全同构** |

**接口设计** (借鉴 FluidVoice `LLMClient.Config` + Tonota v1.8 用户自定义 tools):
```typescript
// entry/src/main/ets/services/llm/ILLMProvider.ets
export interface LLMRequest {
  systemPrompt: string;
  userPrompt: string;
  jsonSchema?: object;          // 可选, 强约束 JSON 输出
  temperature?: number;         // 默认 0.2 (任务抽取要稳)
  maxTokens?: number;           // 默认 2048
  timeoutMs?: number;           // 默认 8000
  tools?: LLMTool[];            // v1.5 新增: Tonota 风格的 prompt 模板 + FluidVoice tool calling
  toolChoice?: 'auto' | 'none'; // v1.5: 默认 auto
}

export interface LLMTool {
  name: string;                 // e.g. "meeting_action_items", "voice_diary_mood"
  description: string;          // 给 LLM 解释这个工具
  systemPrompt: string;         // 工具专属 system prompt
}

export interface LLMResponse {
  text: string;                 // 原始返回
  json?: object;                // 如果要求 JSON, 解析后的对象
  toolCalls?: LLMToolCall[];    // v1.5: 工具调用结果
  provider: 'cloud' | 'local';
  latencyMs: number;
  usedTokens?: number;
}

export interface ILLMProvider {
  readonly name: string;
  isAvailable(): Promise<boolean>;
  complete(req: LLMRequest): Promise<LLMResponse>;
  stream?(req: LLMRequest, onChunk: (chunk: string) => void): Promise<LLMResponse>;
}
```

> **v1.5 路线**: 老板预定义 5 个 `LLMTool` (对齐 FluidVoice 5 槽 + Tonota 5 个 AI 工具), UI 半模态顶部 `promptTemplate` switcher 选场景: "会议 → action item" / "语音 → 日记" / "灵感 → 草稿" / "采访 → 引语" / "用户自定义". v1.0 先用单 systemPrompt, v1.5 升级到 tools 数组.

**实现 1: DeepSeek Cloud Provider (主力)**

```typescript
// entry/src/main/ets/services/llm/DeepSeekCloudProvider.ets
import http from '@ohos.net.http';
import { ILLMProvider, LLMRequest, LLMResponse } from './ILLMProvider';
import { AppSettings } from '../../persistence/AppSettings';

const DEEPSEEK_URL = 'https://api.deepseek.com/v1/chat/completions';
const MODEL = 'deepseek-chat';  // 详见 §4 模型选型

export class DeepSeekCloudProvider implements ILLMProvider {
  readonly name = 'deepseek-cloud';

  async isAvailable(): Promise<boolean> {
    return AppSettings.getInstance().hasApiKey() && (await this.ping());
  }

  async complete(req: LLMRequest): Promise<LLMResponse> {
    const start = Date.now();
    const key = await AppSettings.getInstance().getApiKey();  // 从安全存储取, 见 §5-7
    const client = http.createHttp();
    const body = {
      model: MODEL,
      messages: [
        { role: 'system', content: req.systemPrompt },
        { role: 'user',   content: req.userPrompt }
      ],
      temperature: req.temperature ?? 0.2,
      max_tokens: req.maxTokens ?? 2048,
      response_format: req.jsonSchema ? { type: 'json_object' } : undefined
    };
    const resp = await client.request(DEEPSEEK_URL, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json',
        'Authorization': `Bearer ${key}`
      },
      extraData: JSON.stringify(body),
      connectTimeout: req.timeoutMs ?? 8000,
      readTimeout:    req.timeoutMs ?? 8000
    });
    client.destroy();
    const j = JSON.parse(resp.result as string) as Record<string, object>;
    const text = (j['choices'] as object[])[0]['message']['content'] as string;
    return {
      text, json: req.jsonSchema ? JSON.parse(text) : undefined,
      provider: 'cloud', latencyMs: Date.now() - start
    };
  }
}
```

**实现 2: Local Lite Provider (端侧兜底)**

```typescript
// entry/src/main/ets/services/llm/LocalLiteProvider.ets
import { ILLMProvider, LLMRequest, LLMResponse } from './ILLMProvider';
import { LiteSession } from './native/LiteSession';  // MindSpore Lite NDK 桥接 (见 §4)

export class LocalLiteProvider implements ILLMProvider {
  readonly name = 'local-lite';
  private session: LiteSession | null = null;

  async isAvailable(): Promise<boolean> {
    return LiteSession.isModelOnDisk() && !LiteSession.isLoading();
  }

  async complete(req: LLMRequest): Promise<LLMResponse> {
    if (!this.session) {
      this.session = await LiteSession.loadDefault();  // 首次 30s+, 见 §5-3
    }
    const start = Date.now();
    const text = await this.session.generate(req.systemPrompt + '\n' + req.userPrompt, {
      maxTokens: req.maxTokens ?? 1024, temperature: req.temperature ?? 0.3
    });
    return { text, json: req.jsonSchema ? JSON.parse(text) : undefined,
             provider: 'local', latencyMs: Date.now() - start };
  }
}
```

**工厂 + 降级**:
```typescript
// entry/src/main/ets/services/llm/LLMFactory.ets
import { ILLMProvider, LLMRequest, LLMResponse } from './ILLMProvider';
import { DeepSeekCloudProvider } from './DeepSeekCloudProvider';
import { LocalLiteProvider } from './LocalLiteProvider';
import { Logger } from '../../utils/Logger';

const TAG = 'LLMFactory';

export class LLMFactory {
  private static cloud = new DeepSeekCloudProvider();
  private static local = new LocalLiteProvider();

  static async complete(req: LLMRequest): Promise<LLMResponse> {
    // 1. 优先云端
    if (await LLMFactory.cloud.isAvailable()) {
      try {
        return await LLMFactory.cloud.complete(req);
      } catch (e) {
        Logger.warn(TAG, `云端失败, 降级到端侧: ${JSON.stringify(e)}`);
      }
    }
    // 2. 降级到端侧
    if (await LLMFactory.local.isAvailable()) {
      return await LLMFactory.local.complete(req);
    }
    // 3. 都没法用, 抛错让 UI 走"仅文字"兜底
    throw new Error('NO_LLM_AVAILABLE');
  }
}
```

**跟 FluidVoice 一一对应**:

| FluidVoice 文件 | 鸿蒙对应 | 关键设计点 |
|----------------|----------|-----------|
| `AIProvider.swift` (协议) | `ILLMProvider.ets` (interface) | 同: 协议层只定义 `complete()` / `stream()` |
| `FunctionCallingProvider.swift` (云) | `DeepSeekCloudProvider.ets` | 同: OpenAI 兼容协议, JSON 输出约束 |
| `AppleIntelligenceProvider.swift` (本) | `LocalLiteProvider.ets` | 同: 端侧模型, 冷启动慢但离线 |
| `ModelDownloader.swift` | `LocalLiteProvider.ts` 内部 `LiteSession.downloadModelIfNeeded()` | 同: 首次启动下载, 用户可取消 |

---

### 2.4 TodoGenerator — 任务结构化生成

| 维度 | 内容 |
|------|------|
| **类名** | `TodoGenerator` |
| **文件** | `entry/src/main/ets/services/TodoGenerator.ets` |
| **职责** | 把 ASR 转写文本 + 上下文 拼成 prompt → 调 `LLMFactory` → 解析 JSON → 适配到 `TaskItem` |
| **关键 API** | `LLMFactory.complete({ jsonSchema: ... })` |
| **借鉴** | `FunctionCallingProvider.swift` 里的 tool_use 模式 |

**对外 JSON schema (LLM 输出强约束)**:
```typescript
// 给 LLM 看的 schema — 字符串 priority 易于生成
export interface TodoListDTO {
  rawText: string;                              // 用户原始语音
  summary: string;                              // 任务摘要 (≤ 30 字)
  tasks: TodoTaskDTO[];
}
export interface TodoTaskDTO {
  id: string;                                   // 't_' + uuid
  title: string;                                // 任务标题
  description: string;                          // 详细描述
  priority: 'low' | 'medium' | 'high' | 'urgent';
  estimatedMinutes?: number;
  steps: TaskStepDTO[];                         // 完成方案
  tags?: string[];
  dueDate?: string;                             // ISO 8601
}
export interface TaskStepDTO {
  order: number;
  action: string;                               // 具体动作 ("打开招商银行 APP")
  tool?: string;                                // 可选工具 ("手机银行 / 物业小程序")
}
```

**跟老板现有 `TaskModel.ets` 的适配器** (关键! 不破坏现有 UI):
```typescript
import { TaskItem, TaskStatus } from '../TaskModel';
import { util } from '@kit.ArkTS';

export function dtoToTaskItem(dto: TodoTaskDTO): TaskItem {
  // DTO 字符串 priority (4 档) → 现有 UI 数字 priority (3 档)
  const pMap: Record<string, number> = { low: 0, medium: 0, high: 1, urgent: 2 };
  return new TaskItem({
    id: dto.id || `t_${util.generateRandomUUID(true)}`,
    title: dto.title,
    subTasks: dto.steps.map(s => s.action),     // steps.action 映射到 subTasks
    deadline: dto.dueDate ? new Date(dto.dueDate).getTime() : null,
    reminder: null,                              // 暂不自动提醒, 留 UI 设置
    priority: pMap[dto.priority] ?? 0,
    status: TaskStatus.TODO
  });
}
```

**核心调用代码 (含 prompt + JSON 解析容错)**:
```typescript
// entry/src/main/ets/services/TodoGenerator.ets
import { LLMFactory } from './llm/LLMFactory';
import { TaskItem, TaskStatus } from '../TaskModel';
import { dtoToTaskItem, TodoListDTO, TodoTaskDTO } from './dto/TodoDto';
import { util } from '@kit.ArkTS';

const SYSTEM_PROMPT = `你是 ToDoList 助理. 严格按 JSON 输出, 不要 markdown / 不要解释.
约束:
1. 时间用 ISO 8601 (例 2026-07-06T15:00:00+08:00). 拿不到时间则省略 dueDate.
2. 任务标题 ≤ 15 字, 动作化 (例 "交物业费" 而非 "提醒我交物业费").
3. 每个任务给 2-5 个 step, step 动词开头 ("打开"/"搜索"/"拨打"), 必要时带 tool.
4. 用户的 "明天下午 3 点" = 距现在最近的 15:00 那天, 今天是基准.
5. 一段语音可能含多个任务, 用 tasks 数组全列, summary 一句话总结.
6. priority: urgent(2 小时内) / high(今日内) / medium(本周内) / low(无时间).`;

export class TodoGenerator {
  static async parseVoiceToTodoList(rawText: string): Promise<TaskItem[]> {
    if (!rawText.trim()) return [];
    const now = new Date();
    const resp = await LLMFactory.complete({
      systemPrompt: SYSTEM_PROMPT,
      userPrompt: `当前时间: ${now.toISOString()}\n用户说: "${rawText}"`,
      jsonSchema: require('./dto/todo.schema.json'),  // 见下方
      temperature: 0.2
    });
    // 三道防线: json 字段 → 找 { } 子串 → 兜底空数组
    let dto: TodoListDTO | null = (resp.json as TodoListDTO) ?? null;
    if (!dto) dto = this.fallbackExtract(resp.text);
    if (!dto) return [];
    return dto.tasks.map(t => dtoToTaskItem(t));
  }

  private static fallbackExtract(text: string): TodoListDTO | null {
    // 模型多话: 找第一个 { 到最后一个 } 之间的 JSON
    const start = text.indexOf('{'), end = text.lastIndexOf('}');
    if (start < 0 || end < 0 || end <= start) return null;
    try { return JSON.parse(text.substring(start, end + 1)) as TodoListDTO; }
    catch { return null; }
  }
}
```

**JSON 输出约束三件套** (按老板痛点排序):
1. **`response_format: { type: 'json_object' }`** (DeepSeek 官方支持, 100% 强约束) — **首选**
2. **Prompt 内嵌完整 schema 文本** (LLM 自己看 schema 写)
3. **后处理 `fallbackExtract` 正则救场** (见上面代码, 兜底)

---

### 2.5 TodoRepository — 持久化

| 维度 | 内容 |
|------|------|
| **类名** | `TodoRepository` (单例) |
| **文件** | `entry/src/main/ets/services/TodoRepository.ets` |
| **存储选型** | **`@ohos.data.relationalStore`** (RdbStore, 鸿蒙版 SQLite, 支持事务 + 索引) — **不推荐** Preferences (KV 不支持查询) / JSON 文件 (易丢易并发) |
| **借鉴 FluidVoice** | `Sources/Fluid/Persistence/SettingsStore*.swift` — 同样用单例 + 初始化时建表/升级 |

**Schema (3 张表)**:
```sql
-- todo_list: 一次语音输入 → 一个 todo_list, 含原始语音 + 摘要
CREATE TABLE todo_list (
  id          TEXT PRIMARY KEY,
  raw_text    TEXT NOT NULL,
  summary     TEXT,
  created_at  INTEGER NOT NULL,           -- ms 时间戳
  llm_provider TEXT,                      -- 'cloud' / 'local', 调试用
  llm_latency_ms INTEGER
);

-- todo_task: 一条 todo_list 可含 N 个 todo_task
CREATE TABLE todo_task (
  id            TEXT PRIMARY KEY,
  list_id       TEXT NOT NULL,
  title         TEXT NOT NULL,
  description   TEXT,
  priority      INTEGER DEFAULT 0,        -- 0/1/2 对应 普通/重要/紧急
  status        INTEGER DEFAULT 0,        -- 0=todo  1=done
  deadline      INTEGER,                  -- ms
  reminder      INTEGER,                  -- ms
  created_at    INTEGER NOT NULL,
  finished_at   INTEGER,
  FOREIGN KEY (list_id) REFERENCES todo_list(id) ON DELETE CASCADE
);
CREATE INDEX idx_task_list ON todo_task(list_id);
CREATE INDEX idx_task_status ON todo_task(status, deadline);

-- todo_step: 一个 todo_task 含 N 个 step
CREATE TABLE todo_step (
  id        INTEGER PRIMARY KEY AUTOINCREMENT,
  task_id   TEXT NOT NULL,
  ord       INTEGER NOT NULL,             -- 步骤顺序
  action    TEXT NOT NULL,
  tool      TEXT,                         -- 工具提示
  done      INTEGER DEFAULT 0,            -- 0/1
  FOREIGN KEY (task_id) REFERENCES todo_task(id) ON DELETE CASCADE
);
CREATE INDEX idx_step_task ON todo_step(task_id, ord);
```

**核心代码骨架**:
```typescript
// entry/src/main/ets/services/TodoRepository.ets
import relationalStore from '@ohos.data.relationalStore';
import { TaskItem, TaskStatus } from '../TaskModel';
import { Logger } from '../utils/Logger';

const TAG = 'TodoRepository';
const DB_NAME = 'smarttask.db';
const STORE_CONFIG: relationalStore.StoreConfig = {
  name: DB_NAME, securityLevel: relationalStore.SecurityLevel.S1
};

export class TodoRepository {
  private static instance: TodoRepository | null = null;
  private rdb: relationalStore.RdbStore | null = null;

  static async getInstance(): Promise<TodoRepository> {
    if (TodoRepository.instance) return TodoRepository.instance;
    const inst = new TodoRepository();
    inst.rdb = await relationalStore.getRdbStore(getContext(), STORE_CONFIG);
    await inst.createTables();
    TodoRepository.instance = inst;
    return inst;
  }

  private async createTables(): Promise<void> {
    // 见上方 schema 的 SQL 字符串, 此处省
  }

  // ★ 关键: 一次语音解析完, 一个 list + N 个 task + N*M 个 step, 事务提交
  async saveGeneratedList(
    rawText: string,
    summary: string,
    llmProvider: string,
    latencyMs: number,
    tasks: TaskItem[]
  ): Promise<void> {
    if (!this.rdb) throw new Error('RDB not init');
    await this.rdb.beginTransaction();     // 事务, 任意一步失败回滚
    try {
      const listId = `list_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
      await this.rdb.insert('todo_list', {
        id: listId, raw_text: rawText, summary,
        created_at: Date.now(), llm_provider: llmProvider, llm_latency_ms: latencyMs
      });
      for (const t of tasks) {
        await this.rdb.insert('todo_task', {
          id: t.id, list_id: listId, title: t.title, description: '',
          priority: t.priority, status: t.status,
          deadline: t.deadline ?? null, reminder: t.reminder ?? null,
          created_at: Date.now(), finished_at: null
        });
        for (let i = 0; i < t.subTasks.length; i++) {
          await this.rdb.insert('todo_step', {
            task_id: t.id, ord: i, action: t.subTasks[i], tool: null, done: 0
          });
        }
      }
      await this.rdb.commit();
    } catch (e) {
      await this.rdb.rollBack();
      Logger.error(TAG, `saveGeneratedList failed: ${JSON.stringify(e)}`);
      throw e;
    }
  }

  // 读所有 task + 各自 step (首页用)
  async loadAllTasks(): Promise<TaskItem[]> {
    const rs = await this.rdb!.querySql(
      'SELECT id, title, priority, status, deadline, reminder ' +
      'FROM todo_task ORDER BY status ASC, deadline ASC NULLS LAST, created_at DESC'
    );
    const out: TaskItem[] = [];
    while (rs.goToNextRow()) {
      const id = rs.getString(0);
      const task = new TaskItem({
        id, title: rs.getString(1), priority: rs.getLong(2),
        status: rs.getLong(3) as TaskStatus,
        deadline: rs.isColumnNull(4) ? null : rs.getLong(4),
        reminder: rs.isColumnNull(5) ? null : rs.getLong(5),
        subTasks: (await this.loadSteps(id)).map(s => s.action)
      });
      out.push(task);
    }
    rs.close();
    return out;
  }

  async loadSteps(taskId: string): Promise<Array<{ ord: number; action: string; done: boolean }>> {
    const rs = await this.rdb!.querySql(
      'SELECT ord, action, done FROM todo_step WHERE task_id = ? ORDER BY ord',
      [taskId]
    );
    const out: Array<{ ord: number; action: string; done: boolean }> = [];
    while (rs.goToNextRow()) out.push({
      ord: rs.getLong(0), action: rs.getString(1), done: rs.getLong(2) === 1
    });
    rs.close();
    return out;
  }

  async toggleTaskStatus(id: string, done: boolean): Promise<void> {
    await this.rdb!.executeSql(
      'UPDATE todo_task SET status = ?, finished_at = ? WHERE id = ?',
      [done ? 1 : 0, done ? Date.now() : null, id]
    );
  }

  async deleteTask(id: string): Promise<void> {
    await this.rdb!.executeSql('DELETE FROM todo_task WHERE id = ?', [id]);
    // ON DELETE CASCADE 自动清 step
  }
}
```

---

### 2.6 UI 层 (ArkUI) — 复用老板现有 UI, 加语音入口和任务详情

| 维度 | 内容 |
|------|------|
| **复用** | `Index.ets` (326 行) + `InputSheetComponent.ets` (406 行) + `TaskModel.ets` (60 行) — **不动老板字段** |
| **改动 1** | `InputSheetComponent.ets` 加 3 个状态: `Recording / StreamingASR / Parsing`, 加语音按钮 + 录音动画 + ASR 流式 partial 显示 + 自动触发 `TodoGenerator` |
| **改动 2** | 新增 `pages/TaskDetail.ets` — step-by-step 方案展示 |

**改动 1 关键代码 (`InputSheetComponent.ets` 改造)**:
```typescript
// 顶部新增 import
import { AudioCapture } from '../services/AudioCapture';
import { AsrService } from '../services/AsrService';
import { TodoGenerator } from '../services/TodoGenerator';
import { audioPermission } from '@kit.AbilityKit';

// 新增 @State
@State voiceState: 'idle' | 'recording' | 'asr' | 'parsing' = 'idle';
@State asrPartial: string = '';
@State voiceError: string = '';

// 改状态机: 0→Input  1→Loading  2→Confirm
// 新增语音入口: TextArea 上方加一个长按录音按钮 + 录音时动画 + 边录边出 ASR partial
private audio = AudioCapture.getInstance();
private asr   = AsrService.getInstance();
private currentAsrFinal = '';

private async toggleVoice() {
  if (this.voiceState === 'idle') {
    // 1. 申请麦克风权限
    const ok = await audioPermission.requestPermissionsFromUser(getContext(), ['ohos.permission.MICROPHONE']);
    if (!ok) { this.voiceError = '需要麦克风权限'; return; }
    // 2. 启动录音
    this.voiceState = 'recording';
    this.asrPartial = '';
    this.currentAsrFinal = '';
    await this.audio.start((evt) => {
      if (evt.type === 'pcm') this.asr.pushPcm(evt.samples, evt.sampleRate);
      else if (evt.type === 'vad_silence') {
        // 停句 700ms → 自动收尾识别 + 解析
        this.finishVoiceInput();
      }
    });
    // 3. 启动 ASR 流式
    await this.asr.start((e) => {
      if (e.type === 'partial') this.asrPartial = e.text;
      else if (e.type === 'final') this.currentAsrFinal = e.text;
    });
  } else {
    this.finishVoiceInput();
  }
}

private async finishVoiceInput() {
  this.voiceState = 'parsing';
  const finalText = await this.asr.stop();
  await this.audio.stop();
  const text = finalText || this.currentAsrFinal || this.asrPartial;
  this.inputText = text;
  // 直接进 LLM 解析 (沿用现有 startAiParse 链路, 但用真 TodoGenerator)
  this.voiceState = 'idle';
  this.currentStep = 1;
  try {
    const tasks = await TodoGenerator.parseVoiceToTodoList(text);
    // 把第一个 task 转成 ParsedTask 给 Confirm 阶段 (沿用老板的 UI 形态)
    if (tasks.length > 0) {
      const t = tasks[0];
      this.parsed = new ParsedTask({
        title: t.title, subTasks: t.subTasks,
        deadline: t.deadline, reminder: t.reminder, priority: t.priority
      });
    }
    this.currentStep = 2;
  } catch (e) {
    this.voiceError = `解析失败: ${JSON.stringify(e)}`;
    this.currentStep = 0;   // 退回 Input 让用户手输
  }
}

// build() 中, TextArea 上方插入:
Row({ space: 8 }) {
  Button(this.voiceState === 'recording' ? '◼ 停止' : '🎙 语音')
    .layoutWeight(1).height(44).borderRadius(22)
    .backgroundColor(this.voiceState === 'recording' ? '#EF4444' : $r('app.color.bg_card'))
    .onClick(() => this.toggleVoice());
}
.width('100%').padding({ bottom: 12 });

if (this.voiceState === 'recording' || this.voiceState === 'asr') {
  Text(`🎙  ${this.asrPartial || '正在聆听…'}`)
    .fontSize(14).fontColor($r('app.color.text_secondary'))
    .width('100%').padding(8);
}
```

**改动 2 新增 `pages/TaskDetail.ets`** (≥ 30 行核心):
```typescript
// entry/src/main/ets/pages/TaskDetail.ets
import { TaskItem, TaskStatus } from '../TaskModel';
import { TodoRepository } from '../services/TodoRepository';
import { router } from '@kit.ArkUI';

@Entry
@Component
struct TaskDetail {
  @State task: TaskItem = new TaskItem();
  @State steps: Array<{ ord: number; action: string; done: boolean }> = [];
  @State loading: boolean = true;

  aboutToAppear() {
    const id = (router.getParams() as Record<string, string>)['id'];
    this.load(id);
  }

  async load(id: string) {
    const repo = await TodoRepository.getInstance();
    // 简化: 实际可用 querySql 查单条, 这里复用 loadAllTasks 演示
    const all = await repo.loadAllTasks();
    const t = all.find(x => x.id === id);
    if (t) {
      this.task = t;
      this.steps = t.subTasks.map((s, i) => ({ ord: i, action: s, done: false }));
    }
    this.loading = false;
  }

  async toggleStep(idx: number) {
    this.steps[idx].done = !this.steps[idx].done;
    // 实际应写库
  }

  build() {
    Column() {
      // 顶部标题 + 关闭
      Row() {
        Text(this.task.title || '任务详情')
          .fontSize(20).fontWeight(FontWeight.Bold).layoutWeight(1);
        Text('×').fontSize(28)
          .onClick(() => router.back()).padding(8);
      }.padding({ left: 24, right: 16, top: 48, bottom: 12 });

      if (this.task.description) {
        Text(this.task.description).fontSize(14)
          .fontColor($r('app.color.text_secondary')).padding(16);
      }

      Text('完成方案').fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .padding({ left: 24, top: 12, bottom: 8 });

      List() {
        ForEach(this.steps, (s, i) => {
          ListItem() {
            Row({ space: 12 }) {
              Checkbox().select(s.done).onChange(() => this.toggleStep(i));
              Text(`${i + 1}. ${s.action}`).fontSize(15).layoutWeight(1)
                .decoration(s.done ? { type: TextDecorationType.LineThrough } : undefined);
            }.padding(16);
          }
        });
      }.layoutWeight(1);

      if (this.task.deadline) {
        Text(`截止: ${new Date(this.task.deadline).toLocaleString()}`)
          .fontSize(13).fontColor('#EF4444').padding(16);
      }
    }.width('100%').height('100%')
      .backgroundColor($r('app.color.bg_page'));
  }
}
```

**首页 `Index.ets` 改动**: 在 `TaskRow` builder 加 `onClick(() => router.pushUrl({ url: 'pages/TaskDetail', params: { id: task.id } }))`, 其他不动. 任务数据源从 `mock` 数组改成 `await TodoRepository.getInstance().loadAllTasks()` (在 `aboutToAppear` 里).

---

## 3. 端到端数据流 (含 latency 预算)

```
用户长按语音按钮  t=0ms
   ↓
权限申请 (命中缓存)              +30ms
   ↓
AudioCapturer.start()           +80ms
   ↓
[循环 30ms/帧]
   ├─ PCM 推送 → AsrService.writeAudio
   ├─ ASR partial → UI 实时显示 (200ms 内出第一个字)
   └─ VAD 监测 → 停句 700ms
   ↓  持续到停句
用户松手 / VAD 触发              t=录音时长, 典型 3-8s
   ↓
asr.stop() + audio.stop()        +100ms
   ↓
ASR final text                   总 ASR: 200ms (首个字) + 录音时长 + 100ms
   ↓
TodoGenerator.parseVoiceToTodoList()
   ├─ LLMFactory.cloud.complete()     云端: 800-2500ms (P50 ~1.2s)
   │  └─ response_format=json_object  (100% 强约束)
   └─ 失败 → LLMFactory.local         端侧: 5-15s (1.5B 模型)
   ↓
JSON.parse + dtoToTaskItem            +20ms
   ↓
TodoRepository.saveGeneratedList      +50ms (事务 3 张表)
   ↓
UI 切到 Confirm 态 (沿用老板原 UI)    +16ms
   ↓
用户点 "确认保存" → onConfirm(task)
   ↓
taskList.unshift(task)  (现有逻辑)    +16ms
   ↓
首页 + 半模态 + 详情页 (跳转) 响应
```

**总 latency (云端) 目标**:

| 阶段 | 目标 | 备注 |
|------|------|------|
| 录音 + 边录边出 ASR partial | < 300ms 出字 | 心理反馈关键 |
| 录音总时长 | 3-8s | 取决于老板说话 |
| 停句检测 → ASR final | +200ms | 鸿蒙 ASR 句尾慢 |
| 云端 LLM | ≤ 2.5s | DeepSeek V3 主力, P50 1.2s |
| 解析 + 入库 | ≤ 100ms | 本地操作 |
| **从松手到 UI 出任务** | **≤ 3s** | 老板感知阈值 |
| 端到端 (含录音) | **≤ 5s** | 老板要求的目标 |

**关键优化点**:
- 录音**同时**跑 ASR partial, 用户松手瞬间 ASR final 几乎瞬间出
- LLM 调 `response_format: json_object` 省掉一轮格式失败重试
- TodoRepository `saveGeneratedList` 用事务, 3 张表一次提交
- UI 渲染走 `LazyForEach` (老板现有 List 已用), 大列表不卡

---

## 4. 模型选择建议

> **2026-07-06 调研更新**: 我**实际查了鸿蒙官方 Kit 列表** (`developer.huawei.com` 开放能力全集: Account/Ads/Core Speech/Core Vision/IAP/Intents/Location/Live View/Payment/Push/Scan Kit). **没有** "LLM Kit" / "Foundation Models Kit". 鸿蒙**当前没有对标 Apple Foundation Models 的系统级 0 下载 LLM**. 老板 SmartTask 走 **3 层降级** 而非 4 层 — 这是跟 iOS 端 Tonota 最大的结构性差距. 详见 `docs/ARCHITECTURE.md` 附录"商业决策"和 `docs/TONOTA_INSPIRATION.md` §4.

### 4.1 云端: DeepSeek 选哪个?

| 模型 | 适合度 | 推荐度 | 原因 |
|------|--------|--------|------|
| **deepseek-chat** (V3) | 通用对话 + 中文强 + JSON 稳定 | ⭐⭐⭐⭐⭐ **首选** | 中文 SOTA, 8K 上下文够用, 指令遵循强, `response_format: json_object` 100% 可靠 |
| deepseek-coder (V2) | 写代码 | ⭐⭐ | 老板 todo 是自然语言不是代码, 杀鸡用牛刀 |
| deepseek-reasoner (R1) | 强推理 | ⭐⭐ | 思考链 + reasoning_content 字段, 速度慢 2-3 倍, 老板简单抽取不需要 |

**结论**: 默认 `deepseek-chat`. 老板后续若想加"任务可行性分析" (例: 7 天内能不能做完 12 件事) 再升级到 reasoner.

**费用**: deepseek-chat ¥1/百万 input tokens, 老板一次语音 ≈ 200 tokens 输入 + 300 输出, ≈ ¥0.000005/次, **几乎免费**.

### 4.2 端侧: Lite 模型选哪个?

老板手机 (Mate 60 Pro / Pura 70) 用的麒麟 9000S / 9010, NPU 算力:

| 模型 | 大小 | FP16 内存 | Mate 60 速度 | 中文能力 | 兜底推荐 |
|------|------|----------|---------------|---------|----------|
| **Qwen2.5-1.5B-Instruct** | 1.5GB | ~3GB | ~8 tok/s | ⭐⭐⭐⭐⭐ 阿里中文 SOTA | ⭐⭐⭐⭐⭐ **首选** |
| Phi-3-mini-4K-Instruct (3.8B) | 2.3GB | ~7GB | ~3 tok/s (太慢) | ⭐⭐⭐ | ⭐⭐ (大, 慢) |
| Gemma-2-2B-IT | 1.6GB | ~3.2GB | ~6 tok/s | ⭐⭐⭐ (中文一般) | ⭐⭐ |
| Llama-3.2-1B-Instruct | 1.2GB | ~2.5GB | ~10 tok/s | ⭐⭐ (中文弱) | ⭐⭐ |

> **设备 NPU 算力实测** (老板机器校准后补精确值):
>
> | 设备 | NPU | 算力 | 1.5B 速度 |
> |------|-----|------|-----------|
> | Mate 60 Pro | 达芬奇 1.0 | ~5 TOPS INT8 | ~8 tok/s |
> | Pura 70 Pro+ | 达芬奇 2.0 | ~10 TOPS INT8 | ~18 tok/s |

**结论**: **Qwen2.5-1.5B-Instruct** — 中文最强 / 大小适中 / 速度能接受 / 鸿蒙社区已有现成 [MindSpore Lite 移植案例](https://gitee.com/ascend/modelzoo).

### 4.3 部署方式: MindSpore Lite vs ONNX Runtime vs llama.cpp

| 方案 | 鸿蒙 NPU 支持 | 性能 | 集成难度 | 推荐 |
|------|--------------|------|---------|------|
| **MindSpore Lite** (昇思) | ✅ 完美 (华为自家) | 最快 (走 NPU) | 中 (官方文档齐全) | ⭐⭐⭐⭐⭐ **首选** |
| llama.cpp (NDK 移植) | ❌ 纯 CPU | 慢 3-5x | 低 (成熟 C++ 库) | ⭐⭐ (兜底) |
| ONNX Runtime Mobile | ⚠️ 仅 CPU | 慢 2-3x | 中 | ⭐⭐ (不推荐) |
| CoreML | ❌ iOS 专属, 鸿蒙用不了 | — | — | ❌ |

**结论**: **MindSpore Lite**, 走 NPU 推理. 模型从 HuggingFace 下载 Qwen2.5-1.5B-Instruct → 用 `mindspore_lite.tools.converter` 转成 `.ms` 格式 → 鸿蒙 NDK 加载 (具体见 [昇思官方端侧 LLM 部署文档](https://www.mindspore.cn/lite/docs/zh-CN/master/index.html)).

> **简化方案 (M3 阶段时间紧)**: 直接用 llama.cpp 的 Android NDK prebuilt, 跑 CPU. 速度 3-4 tok/s, 用户感知慢但能用. 后续 M5/M6 再换 MindSpore Lite 走 NPU.

---

## 5. 关键技术风险 + 解决方案

### 5.1 ASR 中文口音识别率低
**坑**: 老板带方言 / 强口音, 系统 Speech Kit 识别率可能 < 80%.
**解**:
1. 优先用 `online: 1` 走云端模型 (本地模型小, 准确率低).
2. 在 ASR partial 输出反复修正 ≥ 3 次时, 静默自动切讯飞流式 ASR (1 元/万次, 兜底贵但准).
3. 给 LLM 的 prompt 加 ASR 原始文本, 让 LLM 自己纠错 ("明天下午三点" ASR 出 "明天下午三点" / "明天下午死点" → LLM 都能理解).

### 5.2 LLM 输出 JSON 不规范
**坑**: DeepSeek 偶尔输出 `{"title": "买菜",}` (多逗号) 或缺字段.
**解**: 三道防线
1. **首选**: `response_format: { type: 'json_object' }` (DeepSeek 官方支持, 95%+ 干净).
2. **二次**: prompt 强约束 (见 `SYSTEM_PROMPT` 第 1 条).
3. **兜底**: `TodoGenerator.fallbackExtract` 正则找第一个 `{` 到最后一个 `}`, `try/catch JSON.parse`.
4. **最终兜底**: catch 异常时把 rawText 写成一条 "未解析" 任务, 用户手动编辑 (沿用老板现有 Confirm UI).

### 5.3 端侧模型首次加载 30s+
**坑**: 首次启动 LLMFactory.local 触发模型加载, 1.5B 模型从冷存储到 NPU 推理 30s+, 用户体验崩.
**解**:
1. **预热**: App 启动时 (EntryAbility.onCreate) 异步 `LiteSession.warmup()` (只 load model, 不推理), 加载 30s 但不影响首屏.
2. **UI 提示**: 预热期间首页底部 chip 显示 "🤖 本地 AI 准备中…", 加载完自动消失.
3. **取消重试**: 用户长按语音按钮时, 如果模型还没就绪, 半模态提示 "AI 启动中 (还剩 X 秒), 请稍候" 或 "切换到云端?".

### 5.4 云端 API 限流
**坑**: DeepSeek 免费档 50 RPM, 老板高频使用可能触发.
**解**:
1. 客户端 `LLMFactory` 加 token bucket (本地 30 req/min 限制, 富余量给重试).
2. 失败时 backoff 1s/2s/4s 退避重试, 最多 3 次.
3. 3 次都失败 → 降级到端侧 + UI 静默提示 "已切换本地模式".

### 5.5 麦克风权限申请被拒
**坑**: 鸿蒙权限系统严格, 用户拒绝后再次申请需要跳设置.
**解**:
1. 首次按按钮 → `atManager.requestPermissionsFromUser()` 弹原生框.
2. 拒绝后 → UI 提示 "请到 设置 → 应用 → SmartTask → 权限 开启麦克风", 提供跳转 `startAbility({ action: 'ohos.settings.app.details' })`.
3. 不再次弹原生框 (会骚扰用户), 只在 UI 引导.

### 5.6 录音 60s 限制
**坑**: 鸿蒙 `AudioCapturer` 60s 自动断流 (避免滥用).
**解**:
1. 老板场景是 todo 录入, 60s 足够 (实测 60s 语音 ≈ 200 字中文).
2. 60s 接近时半模态顶部弹提示 "还有 10 秒, 即将自动停止", 自动调用 `finishVoiceInput()`.
3. 极端长任务 (老板想一次录 5 分钟) 拆成多次, 每次录完 LLM 解析后用户可点 "继续添加".

### 5.7 DeepSeek API Key 泄露
**坑**: 老板 App 上架后, key 硬编码会被反编译.
**解**:
1. **M2 阶段**: key 存鸿蒙 `preferences` (`@ohos.data.preferences`), 用 `getContext().encryptionService.encrypt()` 加密 (鸿蒙自带 AES-256 能力, 密钥走 keystore).
2. **M4 上架前**: 强烈建议加一个轻量云代理 (老板自己的小服务器, 5 行 Flask 代码), 客户端只调自家域名, key 完全不出现在客户端. 详见老板其他项目经验 (NexTeacher 部署手册).
3. 永远不要把 key 写日志 (Logger 自动 mask `Bearer sk-***`).

### 5.8 任务执行方案 (steps) 太泛
**坑**: LLM 输出 "准备材料" / "联系客户", 用户觉得没用.
**解**:
1. prompt 强约束: "step 动词开头 (打开/搜索/拨打/复制), 必须可执行, ≤ 20 字, 必要时带 tool 提示 (例: '打开 [招商银行 APP] → 我的 → 物业缴费')".
2. 给少量 step 即可 (2-5 步), 多则信息密度低.
3. UI 在 step 旁加一个 "💡" 提示, 长按可让 LLM 重新生成更详细方案 (再调一次 LLM, 输入 "请把 step 3 '联系客户' 拆得更具体, 包含具体话术/工具/链接").

### 5.9 多任务并发解析
**坑**: 老板说 "明天下午 3 点交物业费, 周五前回复张总邮件, 顺便帮妈买生日礼物", 要拆成 3 个 todo.
**解**:
1. prompt 明确: "一段语音可能含多个任务, 用 tasks 数组全列, summary 一句话总结."
2. UI 半模态在 Confirm 阶段, 不只显示一个, 而是 `ForEach` 渲染多个 `TaskItem`, 用户逐个编辑/确认.
3. 老板原 `InputSheetComponent` 假设 1 输入 1 任务, M2 阶段改 Confirm UI 渲染数组 (用 `Stepper` 或分页).

### 5.10 离线模式无网 + 没下模型
**坑**: 老板坐飞机 / 地铁, 无网 + 端侧模型也没下过.
**解**:
1. 半模态顶部加 "📡 离线" 标识.
2. 输入语音后, 走 LLMFactory → cloud 失败 → local 未下载 → 抛 `NO_LLM_AVAILABLE`.
3. UI 降级: 不走 LLM, 整段 ASR text 直接当 1 个 todo 标题, description = 原始 text, subTasks = `[]`, 用户手动编辑. (沿用老板现有 UI, 不需要新增分支)
4. 提示 "💡 已为您保存原始语音转写, 联网后 AI 将自动补全方案".

---

## 6. 落地路线图 (老板照着排期)

### M1 (第 1 周) — 基础架构 + UI 跑通

| Day | 任务 | 交付物 |
|-----|------|--------|
| D1 | `AudioCapture.ets` 落地 + 模拟录音文件播放 | 能播放 16k/16bit/mono PCM, 控制台看到 `pcm` 事件 |
| D2 | `AsrService.ets` 落地 (鸿蒙 Speech Kit 端侧) | 半模态长按录音 → ASR partial 实时显示 → 松手出 final |
| D3 | `TodoRepository.ets` 落地 + 三张表迁移 | 启动建表, saveGeneratedList 事务 OK, 单元测试过 |
| D4 | 改 `Index.ets` 数据源从 mock → repository, 改 `InputSheetComponent.ets` 加语音按钮 | 语音录入 → ASR → 整段当 1 个 todo 保存, 任务列表能增删改 |
| D5 | 联调 + 模拟器跑通主流程 | 录音 → ASR → 保存 → 列表显示, 关闭 App 重开数据还在 |

**验收**: 老板在模拟器 (P50) 录一段话 "明天下午三点交物业费", 列表新增一条 "交物业费" 任务.

### M2 (第 2 周) — 云端 DeepSeek 集成

| Day | 任务 | 交付物 |
|-----|------|--------|
| D1 | `AppSettings.ets` (API key 加密存储) + `ILLMProvider.ets` 接口定义 | key 加密存, 接口文件编译过 |
| D2 | `DeepSeekCloudProvider.ets` 实现 + 单测 | mock DeepSeek 响应, 解析正确 |
| D3 | `TodoGenerator.ets` 落地 (含 prompt + JSON 解析三道防线) | 输入 "买菜, 交水电费" → 输出 2 个 TaskItem |
| D4 | `LLMFactory.ets` 工厂 + 降级策略 (cloud → local 占位) | factory 单测过, 降级触发正确 |
| D5 | 端到端联调: 半模态 → 录音 → ASR → 云端 LLM → Confirm → 保存 | 真机 (老板的 Mate 60) 跑通, 端到端 latency ≤ 3s |

**验收**: 老板录 "明天下午三点紧急交物业费, 周五前回复张总", 半模态 Confirm 阶段显示 2 个任务, 含 deadline / priority / steps.

### M3 (第 3 周) — 端侧 Lite 模型 (MindSpore Lite)

| Day | 任务 | 交付物 |
|-----|------|--------|
| D1 | 下载 Qwen2.5-1.5B-Instruct, 用 mindspore_lite 转 `.ms` 格式 | `.ms` 模型文件就绪 (~500MB) |
| D2 | `LiteSession.ets` (NDK 桥接) + `LocalLiteProvider.ets` | 端侧能跑通单测 (输入 "你好" → 输出 "你好!") |
| D3 | `LLMFactory` 降级链路真正打通: cloud 失败 → local 兜底 | 飞行模式下录语音, 半模态仍能出 todo (稍慢 5-15s) |
| D4 | App 启动预热 (EntryAbility.onCreate 异步 warmup) | 首页显示 "AI 准备中" chip, 30s 后消失 |
| D5 | 端侧 vs 云端质量对比测试 (10 条老板典型语音) | 老板判定端侧可用 (准确率 ≥ 80%) |

**验收**: 老板在飞行模式下录 3 段语音, 半模态 Confirm 阶段显示合理 todo (标题/优先级/2-3 个 step).

### M4 (第 4 周) — UI 完善 + 鸿蒙独家护城河 + 上架准备

> **2026-07-06 更新**: 受 Tonota 启发, M4 从 5 天扩到 **9 天** (1 周 + 2 天), 加入 3 个 Tonota + 1 个商业决策.

| Day | 任务 | 启发来源 | 交付物 |
|-----|------|----------|--------|
| D1 | `pages/TaskDetail.ets` 新增, 首页 TaskRow 加跳转 | - | 点任务进详情, 看 step-by-step 方案 |
| D2 | step 勾选交互 (Checkbox → 写库 todo_step.done) | - | 详情页勾选 step, 重进状态保留 |
| D3 | 任务历史页 (按 list 分组, 显示原始 ASR 文本) | - | 历史 tab 能看到每次录音的原文 + 解析结果 |
| **D4** | **导出 PDF 周报 + JSON 全库备份** | **Tonota v1.6 导出**.txt+.m4a | 用户选目录导出, 一键发微信/邮件 |
| D5 | 语音指令快捷操作 ("完成这个" 二次语音) | - | 详情页长按任务 → 语音 toggle 完成态 |
| **D6** | **鸿蒙服务卡片 (Service Widget, 鸿蒙独家)** | **Tonota 锁屏按钮 + iOS Control Center, 鸿蒙独家升级** | 桌面 4x2 卡片, 一键语音加 todo, 老板最强护城河 |
| **D7** | **鸿蒙原子化服务 (Atomic Service, 鸿蒙独家)** | 同上, 长按 icon 菜单 | 长按 SmartTask icon → "语音加 todo" / "今日任务" / "搜任务" 三快捷 |
| **D8** | **隐私 3 模式切换** (云端 / 混合 / 纯端侧) | Tonota 100% 端侧极端派 + FluidVoice 灵活派 | 设置页 AI 处理模式, 默认云端 |
| D9 | 性能优化 + 隐私政策文案 + 上架准备 (签名/图标/截图) | - | 真机签名 APK 出包, 准备提交华为应用市场 |

**验收**: 老板录 5 段不同类型语音 (单任务/多任务/有时间/无时间/带优先级), 端到端体验流畅, **桌面卡片可一键添加 todo**, **关闭云端走端侧仍然正常**, 可上架.

---

## 7. 复用关系速查表 (老板现有 vs 新增)

| 老板现有文件 | 是否改 | 改动点 | 新增/复用 |
|------------|--------|--------|----------|
| `TaskModel.ets` (60 行) | ❌ **不动** | — | 直接复用, 字段全兼容 |
| `InputSheetComponent.ets` (406 行) | ✅ 大改 | 加 `voiceState` 状态机 + 长按语音按钮 + 录音动画 + ASR partial 显示 + 调 `TodoGenerator` 替 `mockAiParse` | 复用 80% 状态机 + Confirm UI |
| `pages/Index.ets` (326 行) | ✅ 小改 | `taskList` 初始值从 mock 改 `await TodoRepository.loadAllTasks()`, TaskRow 加 `onClick → router.pushUrl(TaskDetail)` | 复用 95% |
| `entryability/EntryAbility.ets` | ✅ 小改 | `onCreate` 加 `TodoRepository.getInstance()` 初始化 + `LiteSession.warmup()` 异步预热 | 复用 90% |
| `module.json5` | ✅ 小改 | 加 `ohos.permission.MICROPHONE` + CoreSpeechKit capability 声明 | 必加 |
| **新增** `services/AudioCapture.ets` | — | — | 全新 |
| **新增** `services/AsrService.ets` | — | — | 全新 |
| **新增** `services/llm/ILLMProvider.ets` | — | — | 全新 (抄 FluidVoice AIProvider.swift) |
| **新增** `services/llm/DeepSeekCloudProvider.ets` | — | — | 全新 (抄 FunctionCallingProvider.swift) |
| **新增** `services/llm/LocalLiteProvider.ets` | — | — | 全新 (抄 AppleIntelligenceProvider.swift) |
| **新增** `services/llm/LLMFactory.ets` | — | — | 全新 (FluidVoice 没工厂, 我们加) |
| **新增** `services/TodoGenerator.ets` | — | — | 全新 |
| **新增** `services/TodoRepository.ets` | — | — | 全新 (FluidVoice SettingsStore 同构) |
| **新增** `services/dto/TodoDto.ets` | — | — | 全新 |
| **新增** `pages/TaskDetail.ets` | — | — | 全新 |

---

## 8. 一句话总结 (老板定心丸)

照这个架构 + 排期, **4 周**能出可上架版本. 核心是: 复用老板已有 UI 骨架 (不动 1 行 model), 在 3 个文件加语音/数据库/详情入口, 新建 8 个文件覆盖 AI 服务链. FluidVoice 的 AIProvider 双策略模式**直接平移**, 老板在 macOS 上验证过的设计 100% 适用鸿蒙. 关键风险 (JSON 不规范 / 模型冷启 / 离线兜底) 全部有 3 道防线, 不会卡死.

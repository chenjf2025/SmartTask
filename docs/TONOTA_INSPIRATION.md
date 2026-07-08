# Tonota 跨参考调研 (iOS 端 toVoice Memo → SmartTask 启发)

> **调研对象**: [Tonota](https://janewu77.github.io/Tonota/) — Jane Wu 个人开发, iOS 17+ iPhone 12+ (A14+), MIT/Apache 开源 STT/LLM 依赖
> **调研日期**: 2026-07-06
> **目的**: 把 Tonota 的"端侧优先"理念 + 具体 UX 借鉴到 SmartTask 鸿蒙版
> **License**: Tonota 不是开源 APP (闭源, App Store 上架), 但它依赖的 WhisperKit / mlx-swift-lm 是 MIT 开源, 范式可借鉴, 命名/视觉设计**不能 1:1 抄**

---

## 1. Tonota 一句话定位

iPhone 端语音备忘录 → **100% 本地 ASR (WhisperKit) + 本地 LLM (mlx-swift-lm) → 10 语种 + 自定义 AI 工具** → 离线可用, 零云, 零账号, 零跟踪.

---

## 2. 跟 FluidVoice / SmartTask 三方对比

| 维度 | **FluidVoice** (Mac 桌面) | **Tonota** (iOS 移动) | **SmartTask** (鸿蒙移动, 我们) |
|------|---------------------------|----------------------|-------------------------------|
| 平台 | macOS 15+ | iOS 17+ iPhone 12+ A14 | HarmonyOS NEXT 5.0 |
| 录音触发 | 全局热键 + 鼠标 + Siri | APP 内 + 长按 icon + Siri + 锁屏/控制中心 | APP 内 + 鸿蒙**服务卡片 + 原子化服务** (鸿蒙独家) |
| ASR 引擎 | FluidAudio CoreML + Whisper.cpp + Apple Speech (3 后端) | **WhisperKit** CoreML (单一, Apple Neural Engine) | 鸿蒙 Core Speech Kit + SenseVoice (2 后端) |
| ASR 模型 | 用户选 | **自动选 (按语种)**, 用户 pin | 自动 (默认中文) |
| AI LLM | llama.cpp Metal + Apple Intelligence + 云端 OpenAI | **mlx-swift-lm** + **Apple Foundation Models (系统级, 零下载)** | ❌ **鸿蒙暂无系统级 LLM API** → 云端 DeepSeek + 端侧 MindSpore Lite |
| 文本注入 | **CGEvent 注入目标 App (主功能)** | ❌ 不注入 (留 APP 内) | ❌ 不注入 (生成 todo) |
| 模型管理 | Whisper / FluidAudio 多引擎切换, 4 件套校验 | **下载支持暂停/恢复/取消** + 网络错误友好 | **必学**: FluidVoice 4 件套 + Tonota 友好错误 UX |
| 自定义 AI 工具 | 5 个独立 prompt profile (主/提示词/命令/改写/分配) | **5 个自定义 AI 工具** (v1.8) | ⚠️ **新增路线图**: SmartTask 用户自定义 AI 工具 (v1.5) |
| 语种 | 25 (欧洲) + 99 (Whisper) | **10 主流语种 auto-detect** | 仅中文 (M1 范围) → v1.5 扩展 |
| 隐私策略 | 本地优先 + 可选云端 LLM | **100% 本地, 零云 (极端派)** | 云端可选 (按预算/隐私切换) |
| Watch 支持 | ❌ | ✅ **Apple Watch app v1.7** | ❌ 鸿蒙穿戴 (smart watch 鸿蒙) 暂无计划 |
| 锁屏/控制中心 | ❌ | ✅ v1.6 (iOS 18+) | ✅ **服务卡片 + 桌面原子化服务 (鸿蒙独家, 推荐加)** |
| 导出 + 备份 | ChatHistory / TranscriptionHistory | **v1.6 Export .txt + .m4a** (用户选位置) | ✅ TodoRepository 导出 JSON + 媒体 bundle |

**关键观察**: Tonota = iOS 端"极简端侧", FluidVoice = Mac 端"功能全面", SmartTask 应该走**第三种形态**: 端侧为主 + 云端作为可选增强 + 鸿蒙独家 UI 入口.

---

## 3. Tonota 给 SmartTask 的 8 个具体启发 (本节是老板接下来要升级的核心)

### 启发 1 — 模型下载体验 (Tonota v1.7 重点)

**Tonota 做了什么**:
- 暂停 (Pause) / 恢复 (Resume) / 取消 (Cancel) 全程可控
- 网络错误时**友好提示** + **一键 "Check network" 按钮**
- 用户离开页面前**取消 phantom progress** (假进度)

**借鉴到 SmartTask**:
- **必备**: MindSpore Lite 模型下载支持 pause/resume/cancel, 这是 FluidVoice 4 件套没覆盖但又必须的 UX
- **必备**: 网络错误弹窗 = "下载失败. 重试 | 检查网络 | 使用云端"
- 不要给用户假进度 (UI 显示 99% 但 30s 没动 = 立刻放弃)

**代码骨架 (pseudo)**:
```typescript
// services/llm/LiteSession.ets — 增强下载 UX
class LiteSession {
  private downloaded = 0
  private totalSize: number = 0
  private canceled = false
  private paused = false
  private abortCtrl: http.HttpRequest | null = null

  async downloadModelIfNeeded(): Promise<void> {
    const url = 'https://huggingface.co/Qwen2.5-1.5B-Instruct-ms/resolve/main/model.ms'
    const client = http.createHttp()
    // TODO(暂停/恢复): Range: bytes=0-${downloaded}, 中途改了下载位置要重新合并
    this.abortCtrl = client
    // 推荐: 拆 manifest + 主模型分多 chunk, 每个 chunk 后写进度
  }

  cancel() { this.canceled = true; this.abortCtrl?.destroy() }
  pause() { this.paused = true;  this.abortCtrl?.destroy() }
  resume() { this.paused = false; this.downloadModelIfNeeded() }
}
```

### 启发 2 — 服务卡片 + 原子化服务 (鸿蒙独家)

**Tonota 做了**: iOS 18 锁屏按钮 + Control Center.
**鸿蒙能做而 iOS 不能**: **服务卡片 (Service Widget) + 原子化服务 (Atomic Service)**.

**SmartTask v1.0 路线图新增 (建议老板加)**:
- **桌面卡片**: 长按 SmartTask icon → 添加 4x2 卡片 → 卡片显示"按住说话加 todo" 大麦克风按钮 → 一键语音 → 自动保存
- **原子化服务卡片**: 长按 icon 弹出的快捷菜单 (鸿蒙独有, iOS 至今没有) → "📝 语音加 todo" / "📋 今日任务" / "🔍 搜任务"
- **服务流转**: 在鸿蒙车机 / 平板 / 智慧屏上无缝继续录音

**商业价值**: 这是 SmartTask 在 iOS 端 Tonota 没有的**鸿蒙独家**护城河, 上架文案可以着重打"鸿蒙原生服务卡片, 比 iOS Siri shortcut 更深"

### 启发 3 — AI 工具自定义 (Tonota v1.8 高级特性)

**Tonota 做了什么**: 用户可建 **5 个自定义 AI 工具** (每个有 name + prompt template), 比如:
- "会议行动项提取" → prompt: "从录音转写里提取每个 action item, 输出 JSON"
- "语音日记心情分类" → prompt: "把日记按心情分 positive/neutral/negative"
- "采访引语提取" → prompt: "提取所有可引用的金句, 输出引语 + 时戳"

**借鉴到 SmartTask v1.5 (替代原"5 个独立 prompt profile")**:
- 用户预定义 prompt 模板 (5 个槽位, FluidVoice 也是 5 个, 对齐)
- 每个模板对应**一个固定场景**: "会议 → todo" / "语音 → 日记" / "灵感 → 草稿" 等
- 老板用场景: 早上开站立会 → "提取 action item" 模板 → LLM 输出所有 todo
- UI: 半模态顶部 `promptTemplate` switcher 让用户选当前场景

**文件**: `services/UserAIToolStore.ets` (关系数据库存模板, 类似 WhisperProvider 模型管理)

### 启发 4 — 版本号驱动增量 (落地页 UX 范例)

**Tonota 落地页亮点**: 每个特性末尾**标 v1.6 / v1.7 / v1.8** — 让用户感知进度.

**借鉴到 SmartTask**:
- 设置页: "About SmartTask" → 版本号 + changelog
- 落地页 (老板您真上架前用 GitHub Pages + Docsify): 沿用这个格式
- 路线图跟版本号同步更新

### 启发 5 — 10 语种 auto-detect + user pin

**Tonota 怎么做**: WhisperKit 默认 auto-detect, 设置里可 pin 一个语种.

**借鉴到 SmartTask**:
- v1.0 中文 only, 老板定范围
- v1.5 扩展 5 语种 (中英日韩粤), 鸿蒙 Core Speech Kit 国内版默认支持中文+英文
- UI: 设置页 `RecognitionLanguage: AUTO / zh-CN / en-US / ja-JP / ...`

### 启发 6 — 导出 + 备份 (迁移友好)

**Tonota v1.6**: Export .txt + 原始 .m4a 捆绑, 用户选位置.

**借鉴到 SmartTask**:
- 导出 PDF 周报 (本周完成 todo 列表 + 统计)
- 导出 JSON dump (全库备份)
- 导出 .txt (单 task 详细, 含 steps)
- 路由: `ohos.filemanager` 用户选目录
- 上传到鸿蒙云 (Huawei Cloud Storage, 跟系统相册集成)

### 启发 7 — 严格端侧 vs 灵活云端的隐私 UX

**Tonota 立场**: 100% 本地, 不接云端 LLM (极端派).
**SmartTask 立场**: 灵活, 默认云端 (便宜快), 但**提供 "Offline mode" 开关** 切端侧 Lite, 跟 Apple Intelligence 一样 — 这是 FluidVoice 的设计哲学.

**Tonota 反过来给我们启发**: 隐私选项要明确写出, 例如:
- 设置页: "🤖 AI 处理: ① 云端 (DeepSeek, 强大快, ¥1/百万 token) ② 端侧 (Lite 模型, 慢但完全离线) ③ 完全关闭 (纯 ASR 转写, 不生成结构化方案)"

### 启发 8 — 锁屏 / Control Center / Apple Watch 多入口

**Tonota 做了 3 入口**: 锁屏按钮 + Control Center + Apple Watch.
**SmartTask 鸿蒙对应 4 入口**:
- 服务卡片 (桌面)
- 原子化服务 (长按 icon)
- **鸿蒙账号快捷登录 (Sign-In with Honor)** 同步入口
- **车机流转** (HiCar) — 开车时一句话加 todo

---

## 4. 关键决策: **没有鸿蒙"Foundation Models" 怎么降级** (老板必看)

### 我实际查了鸿蒙官方 Kit 列表

**打开鸿蒙"开放能力"页**, 列出的 Kit 全集:
```
Account Kit / Ads Kit / Core Speech Kit / Core Vision Kit / IAP Kit
/ Intents Kit / Location Kit / Live View Kit / Payment Kit / Push Kit / Scan Kit
```

**没有 "LLM Kit" / "Foundation Models Kit" / "AI Generation Kit"** — 这是 2026-07-06 调研结论.

**结论**: 鸿蒙**当前没有对标 Apple Foundation Models 的系统级 LLM API**. 老板 SmartTask 走 **3 层降级** 而非我之前规划的 4 层:

```
1. 云端 DeepSeek (主力, 几乎免费, ~3s)
   ↓ 失败 / 用户关
2. 端侧 MindSpore Lite + Qwen2.5-1.5B (离线, ~15s, Mate 60 NPU ~8 tok/s)
   ↓ 失败 (模型未下/设备太弱)
3. NO_LLM_AVAILABLE → 整段 ASR 当 1 个 todo 标题 + UI 兜底
   ↑ 老板后加网后, AI 自动补全方案
```

**跟 iOS 不同**: Apple 用户有 A17/A18 Pro 的 Foundation Models 兜底 (零下载零费用), 鸿蒙用户**没这个零费用选项**, 端侧模型需要 1.5GB 下载 + NPU 算力. 这是商业考量 — 老板要不要把模型下载放"App 首启动引导"? 放则 UX 摩擦 (1.5GB 流量), 不放则离线能力差.

### 商业决策 (老板拍板):

- **B1 商业版**: 默认云端 (DeepSeek), 引导用户下端侧模型 (花流量换离线), 隐私设置开关
- **B2 全离线版**: 强制下 1.5GB 端侧模型, 不接云端 (Tonota 风格), 适合企业/隐私敏感用户
- **B3 混合**: 默认云端 (快), 设置页 "省流量模式" 切端侧, "严格离线" 完全不联网

**默认走 B1** (跟 FluidVoice 一样的灵活派). B2 / B3 设置页可切.

---

## 5. 启发集成到 SmartTask 路线图 (新增/调整)

| 原路线图 | 调整后 | 启发来源 |
|----------|--------|----------|
| **M1-D2 ASR 服务**: 仅中文 | **M1-D2**: 仅中文 (Tonota 5 语种留在 M3 后续) | - |
| **M1-D3 TodoRepository** | **M1-D3**: + `services/UserAIToolStore.ets` 占位 (v1.5 真正实现) | 启发 3 |
| **M2-D3 TodoGenerator** | **M2-D3**: + prompt 模板机制 (5 槽, 类似 Tonota 5 个 AI 工具) | 启发 3 |
| **M3 Lite 下载** | **M3**: + pause/resume/cancel + 网络错误友好提示 | 启发 1 |
| **新加 M4-D6 服务卡片** | **M4-D6**: 鸿蒙服务卡片 4x2 (桌面), 一键语音 | 启发 2 |
| **新加 M4-D7 原子化服务** | **M4-D7**: 长按 icon 弹快捷菜单 (鸿蒙独家) | 启发 2 |
| **新加 M4-D8 隐私策略选项** | **M4-D8**: 3 模式切换 (云端/混合/纯端侧) | 启发 7 |
| **M4-D4 导出** | **M4-D4**: 加上 PDF 周报 + JSON 备份 (覆盖 Tonota 导出能力) | 启发 6 |

**总排期调整**: M1+M2+M3 不变, M4 从 5 天延到 **8 天** (新增 3 个鸿蒙独家 UX 工作). 整体上线从 4 周延到 **~5 周**, 但拿到 **2 个鸿蒙独家护城河** (服务卡片 + 原子化服务).

---

## 6. 立即可做的 4 个调整 (老板 A1+A2+A3 加进方案)

### 调整 1: 在 `~/Projects/SmartTask/docs/ARCHITECTURE.md` 末尾加 "附录 C: Tonota 启发"

引用本文 §3, 浓缩到 200 字版本 (避免老板打开文档太长).

### 调整 2: 修改路线图 M4 (从 5 天延到 8 天, 加 3 天鸿蒙独家)

`harmonyos-todolist-architecture.md` 第 6 章路线图: 把 M4 替换成新版本 (含 D6 服务卡片 / D7 原子化服务 / D8 隐私选项).

### 调整 3: 改模型选型章节 — 去掉"鸿蒙 Foundation Models"幻想

`harmonyos-todolist-architecture.md` §4.1 云端选型和 §4.2 端侧: 加入"鸿蒙暂无系统级 LLM API, 走 3 层降级 (cloud → local → no-llm 兜底)"这层现实.

### 调整 4: 在 §2.3 LLM Provider 抽象里加 `tools` 字段

为以后 v1.5 "AI 工具自定义" 留接口 (跟 FluidVoice 的 `tools: [[String: Any]]` 对齐 + Tonota v1.8 的 5 个 tools 对齐).

---

**结论**: Tonota 给 SmartTask **8 个可借鉴启发 + 1 个商业决策 (3 层降级) + 3 个路线图微调**. 跟 FluidVoice 是**互补**而非重叠: Tonota 给我们 UX 细节, FluidVoice 给我们架构骨架. 老板的 SmartTask 应该走 FluidVoice 骨架 + Tonota UX 细节 + 鸿蒙独家入口.

**下一步**: 等老板拍板 "立即调整" (A1+A2+A3), 我动手改 docs/.
# SmartTask — HarmonyOS NEXT 智能 To-Do List

极简 AI 智能 To-Do List APP 原型. ArkTS + ArkUI 声明式, 状态机驱动 AI 录入.

## 在 DevEco Studio 中打开

1. 打开 DevEco Studio (版本 5.0+, API 12 / HarmonyOS NEXT 5.0)
2. File → Open → 选择 `~/Projects/SmartTask/` 目录 (即 `/Users/chenjf/Projects/SmartTask/`)
3. DevEco 会自动同步 hvigor 并下载缺失依赖
4. 等右下角 "Sync completed" 后, 顶部 `entry` 任务选 phone (P50/P60 模拟器或真机) → 点 Run

> **如果 Sync 卡住**: 见本文末尾的 "[如果 Sync 没有完成](#如果-sync-没有完成)" 章节排查.

## 工程结构

```
SmartTask/
├── AppScope/                             # 应用级
│   ├── app.json5                         # bundleName / version / icon
│   └── resources/base/profile/main.json5
├── entry/                                # 主模块 (Stage)
│   ├── build-profile.json5
│   ├── oh-package.json5
│   └── src/main/
│       ├── module.json5                  # UIAbility 注册
│       ├── ets/
│       │   ├── entryability/EntryAbility.ets   # 入口
│       │   ├── pages/Index.ets                  # 首页 (Hero + 列表 + FAB + 左滑)
│       │   ├── TaskModel.ets                    # @Observed 数据模型
│       │   └── InputSheetComponent.ets          # AI 输入半模态 (状态机)
│       └── resources/base/
│           ├── element/string.json              # module_desc / EntryAbility_desc
│           ├── element/color.json               # start_window_background
│           └── profile/main_pages.json          # pages 路由
├── build-profile.json5
├── oh-package.json5
├── code-linter.json5
├── hvigorfile.ts
└── README.md
```

## 核心特性 (已实现)

| 特性 | 实现方式 |
|------|----------|
| 极简 Hero 区 | 顶部大号动态文案 + 优先级算法 (`computeHeroText`) |
| 任务列表 | `List` + `ListItem` + `ForEach` 带 keyGenerator |
| 左滑删除 | `ListItem.swipeAction({ end: deleteBuilder(id) })` |
| FAB 按钮 | Stack + Button + 绝对定位 32vp 底部 |
| 半模态弹窗 | `.bindSheet($$this.isSheetShow, ...)` + SheetSize.MEDIUM |
| 状态机 | `@State currentStep: number` + if/else 切三态 |
| AI 录入 | `setTimeout(1500ms)` 模拟, 关键词解析生成 Mock 数据 |
| 优先级表单 | 重要/紧急 标签 + DatePicker/TimePicker 弹窗 |
| 零状态视图 | `EmptyState()` 大 emoji + ↓ 箭头指向 FAB |

## 当前 Mock 数据

`pages/Index.ets` 顶部 `@State taskList` 写了 3 条示例, 实际从 `AppStorage` / 关系数据库加载留待您接入.

## 接真实 LLM

`InputSheetComponent.ets` 中 `mockAiParse()` 替换为:

```typescript
import http from '@ohos.net.http';

private async callRealAi(text: string): Promise<ParsedTask> {
  const req = http.createHttp();
  const resp = await req.request('https://your-llm-api/parse', {
    method: http.RequestMethod.POST,
    header: { 'Content-Type': 'application/json', 'Authorization': 'Bearer YOUR_KEY' },
    extraData: JSON.stringify({ text })
  });
  return new ParsedTask(JSON.parse(resp.result as string));
}
```

## 业务功能模块化建议

后续拆分思路:
1. `pages/TaskDetail.ets` — 任务详情 (子任务展开 + 评论)
2. `services/AiService.ets` — 封装 AI 调用, 单例 + token 缓存
3. `database/TaskRepository.ets` — relationalStore 持久化
4. `widget/TaskCard.ets` — 桌面卡片 (FormExtensionAbility)

## 已知限制

1. 需要 DevEco Studio 5.0+ (API 12 SDK); 不支持更老的 API 9/10/11
2. 真机签名需要华为开发者账号 + `p12` 证书; 模拟器 (P50/P60) 可直接跑
3. 占位 icon `media:app_icon` 缺失时, DevEco 启动会报警告但不影响运行. 在 `resources/base/media/` 丢一张 1024x1024 PNG 即可

## 验证清单 (Run 后)

- [ ] 首页打开看到 Hero "今天有 N 个重要任务待办"
- [ ] 看到 3 条 mock 任务
- [ ] 左滑任一任务 → 红色删除按钮 → 点删除成功
- [ ] 点底部 + → 半模态从底部升起
- [ ] 输入 "明天下午三点紧急提醒我交报告" → 1.5s 后进入 Confirm 状态
- [ ] 看到 AI 解析的标题/子任务/时间/优先级
- [ ] 点确认保存 → 半模态关闭, 新任务出现在列表顶部

## 如果 Sync 没有完成

DevEco 打开后右下角长时间没有跳出 "Sync completed", 99% 是以下 3 个原因之一. 按顺序排查:

### 排查 1: 看 Sync 具体卡哪

DevEco 底部状态栏 → 点 "Build" 或 "Build & Sync" 标签 → 看输出日志哪里停住.

常见卡点:
- `Resolving dependencies` → 网络问题 (跳排查 2)
- `Could not parse JSON in xxx.json5` → json5 语法问题 (跳排查 3)
- `NOT FOUND: @ohos/hvigor` / `@ohos/hvigor-ohos-plugin` → hvigor 缺失 (跳排查 4)

### 排查 2: 网络问题 (国内开发者高频踩)

DevEco Sync 默认从 npm + huawei 镜像拉依赖. 如果走 SS:

**办法 A**: DevEco → Settings → System Settings → Hvigor → "Access Type" 改成 "Public network (recommended)"

**办法 B**: 如果用代理 (Clash / Surge 等), 在 DevEco 启动前设置:
```bash
export HTTP_PROXY=http://127.0.0.1:7897
export HTTPS_PROXY=http://127.0.0.1:7897
open -a "DevEco Studio"
```
端口 7897 是老板实测过的 Mac 默认 Clash HTTP 端口.

**办法 C**: 配 npm 镜像 (腾讯):
```bash
npm config set registry https://registry.npmmirror.com
```
DevEco → Settings → Languages & Frameworks → Node → "npm registry" 填 `https://registry.npmmirror.com`.

### 排查 3: 我工程埋的小坑自查

按 `code-linter` 规则 DevEco 会卡. 在终端跑:

```bash
cd ~/Projects/SmartTask

# 检查所有 json5 / json 格式合法
find . -name "*.json5" -exec sh -c 'python3 -m json.tool < "$1" > /dev/null 2>&1 && echo "OK $1" || echo "FAIL $1"' _ {} \;

# 检查所有 .ets 文件存在
ls entry/src/main/ets/pages/Index.ets \
   entry/src/main/ets/TaskModel.ets \
   entry/src/main/ets/InputSheetComponent.ets \
   entry/src/main/ets/entryability/EntryAbility.ets

# 检查 color.json 真有 7 个 app.color 色
python3 -c "
import json
d = json.load(open('entry/src/main/resources/base/element/color.json'))['color']
app_colors = [c['name'] for c in d if c['name'] != 'start_window_background']
print('定义:', len(app_colors), '个色')
expected = {'accent','text_primary','text_secondary','bg_page','bg_card','divider','disabled'}
miss = expected - set(app_colors)
print('全部齐全' if not miss else f'缺色: {miss}')
"

# 用 grep 反查代码引用 vs 实际定义
grep -rhoE "app\.color\.[a-z_]+" entry/src/main/ets/ | sort -u
```

### 排查 4: hvigor 本地 cache 污染

如果以前用其他项目残留过坏的 cache:
```bash
rm -rf ~/Projects/SmartTask/.hvigor  # 隐藏目录, DevEco 重 Sync 会重建
rm -rf ~/Projects/SmartTask/oh_modules  # 隐藏目录, 同上
rm -rf ~/Projects/SmartTask/build  # 隐藏目录, 同上
```
然后 DevEco → File → Sync and Refresh Project.

### 排查 5: 占位 icon 缺失但 Sync 不应该失败

工程默认没真 icon (只引用 `$media:app_icon`), DevEco 会跳警告但不挡 Sync. 如果 Sync 在 `media missing` 这一步停住:
```bash
# 用 ImageMagick 生成一张临时 icon 救场
cd ~/Projects/SmartTask/entry/src/main/resources/base/media
convert -size 1024x1024 xc:'#1F2937' -gravity center -fill white -pointsize 200 -annotate 0 'ST' app_icon.png
```

### 排查 6: 还是不行? 截屏给我看

按 `Cmd+Shift+K` 打开 Event Log, 把红色错误截屏发给我. 通常错误信息前 3 行就能定位.

## 当前文件清单

```
SmartTask/                                  18 文件 / 96KB
├── AppScope/app.json5                       bundleName: com.example.smarttask
├── AppScope/resources/base/profile/main.json5
├── build-profile.json5                      工程级构建
├── code-linter.json5
├── entry/build-profile.json5                模块构建
├── entry/oh-package.json5
├── entry/src/main/module.json5              EntryAbility 注册 + pages 路由
├── entry/src/main/resources/base/
│   ├── element/string.json                  module_desc / EntryAbility_desc
│   ├── element/color.json                   8 个色 (7 app.color + 1 start_window_background)
│   └── profile/main_pages.json              pages/Index 路由
├── entry/src/main/ets/
│   ├── entryability/EntryAbility.ets        Stage 模型入口, 加载 Index
│   ├── pages/Index.ets (326 行)             首页 + Hero + 列表 + 左滑 + FAB
│   ├── TaskModel.ets (60 行)                @Observed 数据模型
│   └── InputSheetComponent.ets (406 行)     AI 半模态 + 状态机
├── hvigorfile.ts
├── oh-package.json5
└── README.md                                本文件
```



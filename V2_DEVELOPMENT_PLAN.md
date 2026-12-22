# 声落 · 第二版开发计划

> 基于代码仓库现状与 Typeless 功能对比，标注每个 V2 项的代码基础和具体改动点。

## V1 代码现状摘要

| 文件 | 职责 | 已实现 |
|---|---|---|
| `App.swift` | 菜单栏应用、浮动面板、设置窗口 | 菜单栏图标、`NSPanel` 浮动结果、定时清理、首次引导 |
| `Bailian.swift` | 百炼 API 客户端 | ASR 转写、润色、翻译、**改写**、连接测试；`VoiceAction` 已含 `.rewrite` |
| `HotKeys.swift` | Carbon 全局快捷键 | 注册/注销/取消，支持听写/翻译/改写三个动作 |
| `InputTarget.swift` | 辅助功能选区获取与回填 | `capture()` 取焦点元素、`selection` 读选区、`replace(with:)` 写回、`InputObserver` 监变化 |
| `Preferences.swift` | 用户偏好与持久化 | workspace、smartDictation、language(中/英)、terms、history(7天)、shortcuts；钥匙串存 API Key |
| `Recording.swift` | 录音 | AVAudioRecorder，最长 180 秒，WAV 16kHz，临时文件用完即删 |
| `SettingsView.swift` | 设置界面 | 通用(权限+百炼+智能听写+翻译目标)、快捷键、词典、历史四个 Tab |
| `VoiceController.swift` | 主控制器 | toggle/dismiss/retry/confirmReplacement 完整链路；改写走 `.recognize → .rewrite(instruction:)` 分支；失败时保留原文并提供 Retry（600 秒过期） |
| `build-mac.sh` | 构建 | Universal arm64+x86_64，codesign，输出到 dist/ |

**关键发现：选区语音改写已在 V1 完整实现**——`Bailian.rewrite()`、`InputTarget.selection`/`replace(with:)`、`VoiceController` 的 `.rewrite` 分支、结果面板的「替换选区」按钮均已就位。IMPLEMENTATION.md 也已勾选。

---

## 功能对比与 V2 需求

### 一、听写

| Typeless 功能 | 声落现状（代码级） | V2 需做什么 |
|---|---|---|
| 去口头禅/重复/自我纠正 | ✅ `Bailian.polish()` prompt 已含 | — |
| 自动格式化列表 | ✅ `polish()` prompt 已含 | — |
| 逐字转写 | ✅ `smartDictation=false` 跳过 polish | — |
| 语言变体（繁简、英美） | ❌ `TranslationLanguage` 仅 english/chinese | 扩展枚举，prompt 注入变体偏好 |
| 100+ 语言 / 自动检测 | 🔶 ASR 未传语言提示 | `transcribe()` 加 `language_hint` 参数 |
| 按应用调整语气 | ❌ `polish()` prompt 固定 | 检测前台 App，注入语气指令 |
| 个性化风格 | ❌ 无风格偏好存储 | Preferences 加 `styleDescription`，注入 prompt |
| 交互音效 | ❌ 无音效代码 | NSSound 播放提示音 |

### 二、翻译

| Typeless 功能 | 声落现状 | V2 需做什么 |
|---|---|---|
| 中英双向 | ✅ `TranslationLanguage` 有 english/chinese | — |
| 记住上次目标语言 | ✅ `Preferences.language` 持久化 | — |
| 多目标语言预设 | ❌ Picker 只选一个 | Preferences 存 `[TranslationLanguage]`，面板加切换 |
| 翻译结果本地化 | 🔶 prompt 未强调母语表达 | 完善 `translate()` prompt 措辞 |
| 翻译中切换目标语言 | ❌ 录音时无法切换 | 状态面板显示当前目标语言，点击切换 |

### 三、选区操作（Ask Anything）

| Typeless 功能 | 声落现状 | V2 需做什么 |
|---|---|---|
| 选区语音改写 | ✅ **V1 已完整实现** | ~~P0 核心功能~~ → 已跳过 |
| 只读选区总结/解释 | 🔶 `InputTarget.capture()` 对非文本框返回 `.safe(nil)` | 拓展：非文本框也能取选区，结果弹窗显示 |
| 快捷问答（Ask anything） | ❌ 无 Ask 动作 | 新增 `VoiceAction.ask`，结果弹窗不插入 |
| 语音搜索 | ❌ 无 | 识别搜索意图，打开浏览器 |

### 四、历史与词典

| Typeless 功能 | 声落现状 | V2 需做什么 |
|---|---|---|
| 历史列表/复制/删除 | ✅ `HistorySettings` 已含 | — |
| 历史保留时长 | ✅ 固定 7 天 | `pruneHistory()` 增加可选时长 |
| Retry | ✅ `retryResult()` / `Retry` 结构已有，但**仅限当前会话** | 历史条目支持 Retry → 需缓存音频 |
| 导出音频 | ❌ `Recording` 用完即删 | 可选保留音频到历史条目 |
| 历史反馈 | ❌ `HistoryEntry` 仅有 id/date/action/text | 加 `rating` 字段 |
| 词典手动增删改 | ✅ `DictionarySettings` 已含 | — |
| 词典自动添加 | ❌ 无监听修改逻辑 | `InputObserver` 已监 `kAXValueChanged`，加差异提取 |
| 词典 CSV 导入 | ❌ | `NSOpenPanel` 选 CSV 文件解析 |
| 词典搜索 | ❌ | List 上方加搜索框 |
| 词典分类（手动/自动） | ❌ `terms` 为纯数组 | 改为 `{manual: [String], auto: [String]}` 结构 |

### 五、平台与交互

| Typeless 功能 | 声落现状 | V2 需做什么 |
|---|---|---|
| iPhone 键盘 | ❌ 仅有 Mac 代码 | 第二阶段独立开发 |
| 状态窗口不抢焦点 | ✅ `NSPanel` `.nonactivatingPanel` | — |
| 密码框禁用 | ✅ `isProtected()` 检测 | — |
| 目标变化时复制 | ✅ `canReplace` 逻辑 | — |

---

## V2 开发计划

按优先级排序，分为 **P0（必须做）**、**P1（应该做）**、**P2（可以做）** 三级。
每项标注：改哪个文件、改什么、大致行数。

### P0 · 核心功能补全

#### 1. 只读选区总结与解释
V1 改写只能对 `kAXTextFieldRole`/`kAXTextAreaRole`/`kAXComboBoxRole` 操作，非文本框直接返回 `.safe(nil)` 跳过。Typeless 能对网页、PDF 等只读选区操作。

**改动点：**

| 文件 | 改动 |
|---|---|
| `InputTarget.swift` | `capture()` 中，当 role 不在文本框列表但能读到 `kAXSelectedTextAttribute` 时，也构建 `InputTarget`，加属性 `isEditable: Bool`；`replace()` 在 `!isEditable` 时直接返回 false |
| `VoiceController.swift` | `toggle(.rewrite)` 分支：如果 `captured.isEditable == false`，仍发起改写，`deliver()` 时 `canReplace = false`，结果弹窗只提供复制 |

**评估：当前 `rewrite()` 的 prompt 已支持「总结」「解释」指令（口述即可），核心改动仅在 `InputTarget` 拓展选区获取范围，约 20 行。**

#### 2. 按应用调整语气
当前 `polish()`/`translate()`/`rewrite()` 的 prompt 全部硬编码，无任何上下文注入。

**改动点：**

| 文件 | 改动 |
|---|---|
| `Preferences.swift` | 新增 `appTones: [String: AppTone]`，`AppTone` 为枚举（formal/casual/concise/detailed/custom(String)），UserDefaults 持久化 |
| `Bailian.swift` | `polish()`/`translate()`/`rewrite()` 新增 `tone: AppTone?` 参数，注入 prompt 末尾 |
| `VoiceController.swift` | `toggle()` 时用 `NSWorkspace.shared.frontmostApplication?.bundleIdentifier` 查 `appTones`，传入 Request |
| `SettingsView.swift` | 新增「应用语气」Tab 或在通用 Tab 下加 Section：列出最近使用的前台应用，每个 App 选语气预设 |

**默认预设建议：** `com.apple.mail` → formal，`com.tencent.xinWeChat` → casual，`com.apple.Notes` → concise

#### 3. 词典自动添加
当前 `InputObserver` 已监听 `kAXValueChanged`，但仅在值变化时触发 `invalidate()`（放弃替换能力），未做差异提取。

**改动点：**

| 文件 | 改动 |
|---|---|
| `VoiceController.swift` | `deliver()` 写入后，启动短期监听：记录写入文本，等 `kAXValueChanged` 后读新值，diff 提取新增/修改词 |
| `Preferences.swift` | `terms` 改为 `{manual: [String], auto: [String]}` 结构（或 `[(word: String, source: Source)]`），`updateAutoTerm()` 方法去重添加 |
| `SettingsView.swift` | 词典 Tab 分「手动添加」「自动添加」两个 Section，自动添加区支持审核/删除 |
| `Bailian.swift` | `transcribe()` 的 `terms` 参数合并 manual + auto |

**技术难点：** 辅助功能的值变化回调不含 diff，需在 `deliver` 后保留 `originalText`，回调时取 `newValue` 做字符串 diff。简易方案：按词 split 取差集。约 40 行核心逻辑。

---

### P1 · 体验完善

#### 4. 语言变体与多目标语言
当前 `TranslationLanguage` 仅有 english/chinese 两个枚举值。

**改动点：**

| 文件 | 改动 |
|---|---|
| `Bailian.swift` | `TranslationLanguage` 扩展：加 japanese/korean/french/german/spanish；每个 case 加 `promptHint`；`transcribe()` 加 `languageHint: String?` 参数，传入 `asr_options.language_hint` |
| `Preferences.swift` | 新增 `languageVariants: [String: String]`；`targetLanguages: [TranslationLanguage]` 替代单个 `language` |
| `SettingsView.swift` | 通用 Tab「翻译目标」改为多选 + 拖拽排序；新增「语言变体」设置 |
| `VoiceController.swift` | 翻译时用 `targetLanguages.first` 为默认，状态面板显示可切换列表 |

#### 5. 历史增强
当前 `HistoryEntry` 仅存 id/date/action/text，无音频、无评分。

**改动点：**

| 文件 | 改动 |
|---|---|
| `Preferences.swift` | `HistoryEntry` 加 `audioFile: String?`、`rating: Int?`（1-5）；`pruneHistory()` 改为根据 `historyRetention` 枚举计算截止时间 |
| `Preferences.swift` | 新增 `historyRetention` 枚举：`hours24 / week1 / month1 / year1 / forever` |
| `Recording.swift` | `finish()` 不立即删文件，改由调用方决定；新增 `keepAudio() -> URL?` 复制到持久目录 |
| `VoiceController.swift` | `deliver()` 时可选保留音频（`settings.keepAudio`），关联到 `HistoryEntry` |
| `SettingsView.swift` | 历史 Tab：保留时长 Picker；条目加 Retry 按钮（需 `audioFile` 非空）；加评分按钮 |

**音频持久目录：** `~/Library/Application Support/com.shengluo.mac/audio/`，`removeAbandonedAudio()` 同步清理过期文件。

#### 6. 交互音效

| 文件 | 改动 |
|---|---|
| `VoiceController.swift` | `toggle()` 开始录音时 `NSSound(named: "Tink")?.play()`；`deliver()` 成功提示音；`report()` 失败 `NSSound(named: "Basso")?.play()` |
| `Preferences.swift` | 新增 `soundEnabled: Bool`（默认 true） |
| `SettingsView.swift` | 通用 Tab 加「提示音」Toggle |

**约 15 行，用系统内置音效即可。**

#### 7. 词典 CSV 导入与搜索

| 文件 | 改动 |
|---|---|
| `SettingsView.swift` | `DictionarySettings` 顶部加搜索框 `@State searchQuery`，`List` 过滤；加「导入 CSV」按钮，`NSOpenPanel` 选文件，解析首列 |
| `Preferences.swift` | `importTerms(from csvLines: [String]) -> Int` 批量添加，去重 |

---

### P2 · 扩展功能

#### 8. 个性化风格
`Preferences.swift` 加 `styleDescription: String`，`Bailian.swift` 各 prompt 末尾追加。设置页加文本框。约 10 行。

#### 9. 快捷问答（Ask Anything）
新增 `VoiceAction.ask`，无选区，语音提开放问题 → `Bailian.ask()` → 结果弹窗显示（不插入）。需改 `Bailian.swift`（加 `ask()`）、`VoiceController.swift`（加 `.ask` 分支）、`Bailian.swift` 枚举加 case。约 30 行。

#### 10. 语音搜索
`VoiceController.deliver()` 中识别搜索意图（text 以「搜索…」开头），`NSWorkspace.shared.open(URL)` 打开 Google/YouTube。约 15 行正则。

---

## 技术债务与基础设施（V2 必做）

| 项目 | 现状 | V2 需做什么 |
|---|---|---|
| 测试 | 无测试代码 | `Bailian.swift` prompt 构建、`InputTarget` 选区获取/替换、`Preferences` 词典自动添加等核心逻辑补 XCTest |
| 日志 | 无结构化日志 | `os.log` / `Logger` 记录 API 调用耗时、失败状态码、权限异常，写入 `~/Library/Logs/com.shengluo.mac/` |
| Prompt 外置 | `polish()`/`translate()`/`rewrite()` prompt 硬编码在 `Bailian.swift` | 抽到 `Resources/Prompts/` 目录下的 `.txt` 文件，`Bailian` 初始化时加载，便于迭代无需重编译 |
| 音频缓存 | `Recording` 用完即删，Retry 仅限当前会话 600 秒 | 持久化音频到 Application Support，历史条目关联，过期清理 |
| API 限流 | 429 直接报错 | `VoiceError.service(429)` 加自动退避重试（最多 1 次，等 2 秒），失败再报错 |
| `InputTarget` 重试 | `AXUIElementSetMessagingTimeout` 0.15 秒偶尔超时 | 非文本框取选区时可放宽到 0.5 秒 |

---

## V2 不做的事

| 功能 | 原因 |
|---|---|
| Windows / Linux / Android | 项目定位 Mac + iPhone 自用 |
| 多用户/协作 | 个人使用 |
| 云同步历史/词典 | 本地优先，钥匙串已在本地 |
| 语音唤醒 | 全局快捷键已够用，语音唤醒增加功耗和误触发 |
| 实时流式转写 | V1 整段提交已可工作，流式需百炼 WebSocket 支持，后续优化 |
| 联网问答（RAG） | V2 先做本地选区操作，联网问答需额外后端 |
| iPhone 键盘 | 独立第二阶段，与 V2 Mac 功能并行但不阻塞 |

---

## 建议开发顺序

```
第 1 步：P0-1 只读选区总结与解释   ← 改动最小（~20 行），复用 V1 改写全链路
第 2 步：P0-2 按应用调整语气       ← 听写体验提升最明显，prompt 注入 + 设置 UI
第 3 步：P0-3 词典自动添加         ← 减少手动维护，长期价值高
第 4 步：P1-4 语言变体和多目标语言  ← 国际化基础
第 5 步：P1-5 历史增强             ← 日常使用便利性
第 6 步：P1-6 交互音效             ← 15 行体验打磨
第 7 步：P1-7 词典 CSV 导入与搜索  ← 效率工具
第 8 步：技术债务（测试/Prompt外置/日志）  ← 功能稳定后补基础设施
第 9 步：P2 按需选择
```

---

## 实现与自动化测试

P0、P1、P2 和技术债务项已落地。请求使用百炼公开的 `asr_options.language`，自动模式省略该字段。历史音频默认关闭；重试有音频的历史项会原位更新结果。在语音问答中明确发起搜索后，可确认打开 Google 或 YouTube。

运行 `./Scripts/test-mac.sh` 执行离线测试，覆盖选区 UTF-16 边界、提示词、百炼 429 退避、词典 CSV 与纠正、旧偏好迁移和历史音频清理。以下真机验收保持待验证。

## 验收标准

在 V1 验收清单基础上，V2 新增：

- [ ] **只读选区操作。** 在 Safari 打开任意网页，选中一段文字，按 `⌥⇧R`，语音说「总结一下」→ 弹窗显示总结，可复制。
- [ ] **按应用语气。** 配置微信=随意、邮件=正式后，分别在两个应用听写同一段话，确认输出语气差异。
- [ ] **词典自动添加。** 润色结果中手动改掉一个术语拼写，该术语出现在词典「自动添加」分区，下次听写识别正确。
- [ ] **多目标语言。** 预设英/日两个目标语言，翻译时在状态面板切换，结果语言正确。
- [ ] **历史 Retry。** 对一条有音频的历史记录点击 Retry，重新处理，结果更新。
- [ ] **历史保留时长。** 切换保留时长到「1 个月」，验证过期条目被清理。
- [ ] **提示音。** 开始/完成/失败三种场景播放不同提示音，关闭后静默。


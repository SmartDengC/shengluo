# 声落 Shengluo

声落是一款面向个人使用的语音输入工具。按下快捷键说话，整理好的文字会填到你正在编辑的输入框。说中文可以直接得到英文草稿，选中文字可以口述改写，适合写消息、邮件和笔记。

**当前状态**　Mac 版已实现，支持构建面向 macOS 15 及以上的 Universal 应用。iPhone 语音键盘待真机验证。

## 功能

| 功能 | 说明 |
| --- | --- |
| 智能听写 | 补标点，去掉口头禅和重复，识别口头自我纠正，整理口述步骤为列表。例如「周二，呃，改成周三下午三点」→「周三下午 3 点」。 |
| 原始转写 | 跳过润色，保留识别模型的原始输出。 |
| 多语言语音翻译 | 支持中、英、日、韩、法、德、西等目标语言，录音中可切换，记住上次选择。 |
| 选区语音改写 | 选中文字，说「缩短一点」「改正式一些」或「翻成英文」，预览后确认替换。 |
| 只读选区总结与解释 | 在网页或文档中选中文字，口述「总结一下」「解释一下」，弹窗显示结果。 |
| 应用语气与个人风格 | 根据前台应用和个人偏好调整输出风格，支持繁简和英美用字。 |
| 语音问答与搜索 | 口述提问，或说「搜索…」「搜索 YouTube:…」后打开浏览器。 |
| 个人词典 | 手动编辑、从听写纠正中自动学习、搜索和导入 CSV。 |
| 本机历史 | 复制、删除、评分和保留时长设置。可启用音频保留以支持重试和导出。 |
| 快捷键与回填 | 听写、翻译、改写、问答各有一个可自定义的全局快捷键。焦点变动时可从结果窗口复制文字。 |
| iPhone 语音键盘 | 在微信、备忘录等支持第三方键盘的输入框里，从键盘发起语音输入并回填。 |

## 构建

### Mac 端

需要带 macOS 15 或更新 SDK 的 Xcode。

```sh
./Scripts/build-mac.sh
```

脚本生成签名的 `dist/Shengluo.app`，同时包含 `arm64` 和 `x86_64`。默认使用本机临时签名，可通过 `SHENGLUO_SIGN_IDENTITY` 指定签名身份。

### iPhone 端（iOS 17+）

需要 Xcode 16 或更新版本（含 iOS SDK）。iPhone 工程位于 `ios/ShengluoIOS.xcodeproj`，复用 `Sources/` 中与平台无关的核心代码与 `Resources/Prompts/`。

模拟器编译（无需签名证书）：

```sh
./Scripts/build-ios.sh
```

真机运行与语音键盘调试：在 Xcode 中打开 `ios/ShengluoIOS.xcodeproj`，为 `ShengluoIOS` 与 `ShengluoKeyboard` 两个 Target 配置相同的 Apple Developer Team、App Group（`group.com.shengluo.ios`）和 Keychain Sharing 后安装到真机；随后在系统「设置 → 通用 → 键盘 → 键盘 → 添加新键盘…」添加「声落」并开启「允许完全访问」。

在输入框里切到声落键盘，点麦克风后在当前 App 内口述，再点一次停止。键盘内直接听写是试用功能，需要完整访问和麦克风权限，单次最长 60 秒。输入位置变化时，可点键盘上的「填入」。

在声落设置里关闭「键盘内直接听写（试用）」可切回由声落 App 启动麦克风的流程。切换输入法或收起键盘时会关闭麦克风。

## 使用

1. 打开声落设置，授予麦克风和辅助功能权限。填入百炼华北 2（北京）的业务空间 ID（或旧版域名 `dashscope.aliyuncs.com`）和 API Key，保存后点「测试文本服务」确认连通。
2. 在输入框按 `⌥⇧D` 听写，或按 `⌥⇧T` 翻译。再按一次结束，按 `Esc` 取消。北京业务空间的 Mac 听写最长 59 分 30 秒。其他语音模式及使用自定义非北京业务空间主机的录音最长 3 分钟。
3. 选中文字后按 `⌥⇧R`，口述改写要求，再按一次结束。预览后确认替换。选中只读文字时，也可口述「总结一下」或「解释一下」。
4. 按 `⌥⇧A` 开始问答。说「搜索…」后可在面板确认打开浏览器。
5. 输入位置变化或应用无法写入时，从结果面板复制文本。翻译失败时可复制原始转写或单独重试。

四个快捷键均可在设置中修改。听写和翻译按下即开始录音，短按松手后可继续说话，再按一次结束。按住至少 400 毫秒后松手结束，也可在快捷键设置中关闭按住说话。

打开声落设置时，Dock 会显示声落图标。关闭设置后，图标会从 Dock 移除。

听写和翻译优先通过辅助功能填入原输入框。需要自动粘贴时，声落只在本机临时写入剪贴板，并在剪贴板未变化时恢复原内容。检测到密码框、保护标记无法读取，或焦点与原输入位置不符时，可在结果面板查看文字。

声落设置窗口支持 Mac 常用快捷键。用 `⌘Q` 退出声落，`⌘W` 关闭窗口，`⌘,` 打开设置。在文本输入框中，用 `⌘A` 全选，`⌘X` 剪切，`⌘C` 复制，`⌘V` 粘贴，`⌘Z` 撤销，`⇧⌘Z` 重做。密码框沿用 macOS 的安全输入行为。

## 获取百炼 API Key

声落使用阿里云百炼的 `qwen3-asr-flash`（语音识别）和 `qwen-flash`（润色/翻译/改写），需北京地域的凭证。

1. 注册 [阿里云账号](https://www.aliyun.com) 并完成个人实名认证。
2. 搜索「百炼」→ 进入大模型服务平台控制台 → 开通服务（免费额度自动到账）。
3. 左侧菜单 → API Key → 创建 API Key（归属业务空间选「默认」，权限选「全部」）。**密钥只显示一次，立刻复制保存。**
4. 记录业务空间 ID（左侧菜单 → 业务空间管理）。如果百炼控制台显示的是旧版域名，也可以直接填写 `dashscope.aliyuncs.com`。
5. 建议在百炼控制台开启「免费额度用完即停」，避免额度耗尽后自动按量扣费。

## 架构

```mermaid
flowchart LR
    A["Mac 全局快捷键"] --> B["本机录音"]
    B --> C["流式听写 / 整段识别"]
    C --> P["保存最终原文和录音"]
    P -->|"原始转写"| E["输出结果"]
    P -->|"润色或翻译"| D["百炼 qwen-flash"]
    D --> E
    E --> F{"原输入位置仍有效？"}
    F -->|"是"| G["填入原输入框"]
    F -->|"无法确认"| H["显示可复制结果"]
```

- **Mac 客户端**　SwiftUI + AppKit 原生菜单栏应用，通过 macOS 辅助功能核对焦点并回填文字。Intel 与 Apple 芯片共用一个 Universal `.app`。
- **识别与文本处理**　Mac 听写录音时向百炼北京业务空间流式转写，停录后先保存 WAV，再取得最终转写并保存原文，最后进入文本处理。其他语音模式在停录后提交整段音频。
- **凭证与数据**　API Key 存入系统钥匙串，词典与历史保存在本机。音频默认临时保留，开启历史音频后才持久保存。

### 百炼实时听写协议

- 北京业务空间使用 `wss://{WorkspaceId}.cn-beijing.maas.aliyuncs.com/api-ws/v1/inference` 和 `fun-asr-realtime`。发送 `run-task`，收到 `task-started` 后按序发送约 100 ms 的二进制 PCM（16 kHz、单声道、16 位小端）。停录后发送 `finish-task`，等待 `task-finished`。只收录 `sentence_end=true` 的连续句子，有未收尾的句子时整条流回退。 [WebSocket 接入](https://help.aliyun.com/zh/model-studio/fun-asr-realtime-websocket-api) [客户端事件](https://help.aliyun.com/zh/model-studio/fun-asr-client-events) [服务端事件](https://help.aliyun.com/zh/model-studio/fun-asr-server-events)
- 个人词表使用 `payload.input.context` 中角色为 `user` 的单条 `input_text` 领域词表，最多 400 字符，只传正词。阿里云另提供需预先创建词表的 `parameters.vocabulary_id`。 [识别准确率与词表](https://help.aliyun.com/zh/model-studio/improve-asr-accuracy)
- 官方实时音频表未限制该模型的总大小或时长。业务空间专属入口的请求超时为 3600 秒，应用提前 30 秒停录以留出收尾时间。心跳参数支持持续发送静音时维持连接，服务端可能在 23 秒内未收到消息时断开。北京默认额度为每分钟 1200 次和 200 路并发。 [音频规格](https://help.aliyun.com/zh/model-studio/real-time-speech-recognition-user-guide) [专属域名](https://help.aliyun.com/zh/model-studio/regions/) [错误码](https://help.aliyun.com/zh/model-studio/error-code-start) [限流](https://help.aliyun.com/zh/model-studio/rate-limit)
- 建连失败、流断线、音频不连续或转写未收尾时，用完整 WAV 回退到 `qwen3-asr-flash`。该模型官方上限为 10 MB 和 5 分钟，应用对 Base64 和 JSON 请求体保留上传限制。超限时保留 WAV 并在面板提示。 [整段识别限制](https://help.aliyun.com/zh/model-studio/non-realtime-speech-recognition-user-guide)
- 上述协议为官方支持范围。离线测试验证客户端收尾与回退，实际业务空间的模型权限、热词效果、长录音稳定性和真机延迟需在目标环境验证。

Mac 智能整理在去掉首尾空白后从 1800 字符起分段，目标每段约 850 字符，同时最多处理 3 段。每段只附带相邻上一段原文的最后 160 字符。段落和列表按原顺序合并。任一段失败时保留原始转写供复制或重试。

## 项目结构

```
Sources/
  App.swift           菜单栏应用、浮动面板、设置窗口
  Bailian.swift       百炼 API 客户端、VoiceAction 枚举
  HotKeys.swift       Carbon 全局快捷键
  InputTarget.swift   辅助功能选区获取与回填
  Preferences.swift   用户偏好持久化、历史、凭证
  Recording.swift     录音
  SettingsView.swift  设置界面
  VoiceController.swift 主控制器
Resources/
  Info.plist
  Prompts/            提示词模板（可在应用包内替换后重签名）
Scripts/
  build-mac.sh        Universal 构建
  test-mac.sh         离线测试（无需 API Key）
```

## 测试与诊断

```sh
./Scripts/test-mac.sh
```

离线 XCTest，覆盖选区边界、提示词构建、429 退避、词典 CSV 与纠正、旧偏好迁移和历史音频清理。Safari 只读选区、第三方输入框回填和真实百炼调用需真机验证。

历史录音默认关闭。启用后保存在 `~/Library/Application Support/com.shengluo.mac/audio/`，关闭时清除。诊断日志在 `~/Library/Logs/com.shengluo.mac/runtime.log`。

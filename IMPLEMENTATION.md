# 声落 · 实施计划

## 项目目标

**声落（Shengluo）** 取「声音落成文字，文字落到光标处」之意。项目面向个人使用，参考 Typeless 的听写、翻译和文本编辑体验，采用原创界面。首个可安装版本面向 Mac，使用个人阿里云百炼凭证。iPhone 版以冷启动也能从键盘发起听写为交付条件。

## 第一阶段 · Mac 自用版

### 原生应用和输入流程

- [ ] 用 SwiftUI 和 AppKit 构建菜单栏应用，最低支持 macOS 15。交付包含 `x86_64` 和 `arm64` 的同一个 Universal `.app`。
- [ ] 听写和翻译各有一个可自定义的全局快捷键。按一次开始，再按一次结束，按 `Esc` 取消。录音和处理状态通过不抢焦点的窗口显示。
- [ ] 开始时记录当前输入位置，结果就绪后用 macOS 辅助功能核对目标，再把文本写入原输入框作为草稿，由用户发送。目标变化或无法确认时，显示可复制的结果。密码框禁用语音输入。
- [ ] 首次使用时引导用户授权麦克风和辅助功能，并检查百炼配置。开发环境已确认是 Intel Mac、macOS 15.8.1，当前启用的是命令行工具。开发前准备兼容的完整 Xcode，例如 Xcode 26.3。[Xcode 系统要求](https://developer.apple.com/xcode/system-requirements/) · [Apple 通用二进制构建指南](https://developer.apple.com/documentation/apple-silicon/building-a-universal-macos-binary)

### 听写、翻译、词典与历史

- [ ] 用百炼北京地域的 `qwen3-asr-flash` 转写，`qwen-flash` 负责润色和翻译。首版在录音结束后提交整段音频，验证普通话、英语及中英混说。客户端直连百炼，API Key 保存在系统钥匙串。[百炼语音识别 API](https://help.aliyun.com/zh/model-studio/qwen-asr-api-reference) · [百炼文本 API](https://help.aliyun.com/zh/model-studio/qwen-api-via-openai-chat-completions)
- [ ] 默认使用智能听写，自动补标点，去掉口头禅和重复，保留最后一次明确的口头自我纠正，并把口述步骤整理成列表。比如「周二，呃，改成周三下午三点」应转成「周三下午 3 点」。保留原始转写模式供逐字记录使用。[Typeless 听写指南](https://www.typeless.com/help/quickstart/dictate)
- [ ] 语音翻译首版支持中英双向，记住上次使用的目标语言。润色失败时提供原始转写，翻译失败时保留原文并提供单独重试。[Typeless 翻译指南](https://www.typeless.com/help/quickstart/translate)
- [ ] 个人词典支持手动添加、编辑和删除人名、项目名及术语，并将词条用作识别上下文。文字历史默认仅在本机保留 7 天，支持复制、删除和关闭。音频只为当前处理或重试临时保留。[Typeless 历史与词典](https://www.typeless.com/help/quickstart/history-and-dictionary)

## 第二阶段 · iPhone 语音键盘

- [ ] 先做最小真机原型。完成一次性设置和授权后，分别在主 App 被结束、手机重启的情况下，从微信或备忘录的第三方键盘点麦克风，完成录音、转写和原输入框回填。允许系统短暂切换应用，每次听写都必须从键盘发起。
- [ ] 用公开 API 验证完整链路。第三方键盘扩展无法直接录音，目前公开文档没有给出从冷启动键盘唤起主 App 录音的受支持路径。若冷启动需要用户先手动打开主 App，或公开 API 无法实现，iPhone 保持在验证阶段，按计划先交付 Mac。[Apple 键盘开发指南](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html) · [Apple 审核指南](https://developer.apple.com/app-store/review/guidelines/#extensions) · [Typeless 的 iOS 切换说明](https://www.typeless.com/help/release-notes/ios/when-does-app-switching-happen)
- [ ] 真机验证通过后完成自用签名安装版。由主 App 管理录音、百炼请求和凭证，键盘通过 App Group 交换会话状态和待插入结果。复用 Mac 的转写、润色及翻译逻辑，通过键盘的文本代理插入结果。[Apple App Groups 文档](https://developer.apple.com/documentation/xcode/configuring-app-groups) · [Apple 键盘文本交互文档](https://developer.apple.com/documentation/uikit/handling-text-interactions-in-custom-keyboards)

## 后续功能

- [ ] Mac 先加入选区语音改写。支持「缩短一点」「改正式一些」「翻成英文」，先预览，再由用户确认替换。
- [ ] 后续再评估只读选区的总结和解释、按应用调整语气、联网问答和快捷操作。[Typeless 功能概览](https://www.typeless.com/) · [Typeless Ask Anything](https://www.typeless.com/ask-anything)

## 验收清单

- [ ] **Mac 安装和输入。** 用 `lipo -archs` 核实安装包主程序包含 Intel 和 Apple 芯片架构，并分别在两种真机上安装。在微信、备忘录和 Chrome 的文本框验证全局快捷键、听写、翻译和回填。
- [ ] **文本质量。** 用普通话、英语和中英混说样本覆盖人名、术语、日期、金额、列表及口头自我纠正。确认润色保留原意、翻译保留关键信息，并记录从结束录音到文字可用的耗时。
- [ ] **权限与失败处理。** 验证拒绝麦克风或辅助功能权限、断网、服务失败、主动取消、切换输入框与密码框。确认失败时能恢复可用结果，且结果不会写入错误位置。
- [ ] **iPhone 交付。** 在主 App 被结束和手机重启后分别验证键盘发起、停止录音和原输入框回填。另测权限拒绝、来电打断和切换输入框。

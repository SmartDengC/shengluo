# Shengluo Bot 协作架构 - 快速开始

## ✅ 已完成：工作区创建

所有 Bot 工作区已成功创建：

```bash
# 查看工作区列表
orca worktree list
```

你将在 Orca 中看到以下工作区：

| 工作区 | 分支 | 职责 |
|--------|------|------|
| **coordinator** | `smartdengc/coordinator` | 项目协调器 - 统一任务分配 |
| **core-dev** | `smartdengc/core-dev` | 核心逻辑开发 |
| **ai-integration** | `smartdengc/ai-integration` | 百炼 API 集成 |
| **ui-ux** | `smartdengc/ui-ux` | 界面交互开发 |
| **testing** | `smartdengc/testing` | 测试与验收 |

---

## 🚀 如何使用

### 方法 1: 通过 Orca 界面 (推荐)

1. **打开 Orca 应用**
2. **在左侧工作区列表中找到 `shengluo` 项目**
3. **展开后看到 5 个子工作区**
4. **点击 `coordinator` 工作区**
5. **在聊天界面输入任务**

```
你："实现 P0-1 只读选区总结与解释"
```

Coordinator 会自动：
- 分析任务
- 分配给 core-dev bot
- 等待完成
- 调用 testing bot 验证
- 向你汇报结果

---

### 方法 2: 通过命令行

```bash
# 查看所有工作区
orca worktree list

# 查看某个工作区的状态
orca worktree show --name coordinator

# 激活工作区 (在 Orca 界面中打开)
orca worktree activate --name coordinator
```

---

## 🤖 Bot 协作流程

### 典型任务流程

```
你 (用户)
  ↓ 在 coordinator 工作区输入任务
"实现 P0-2 按应用调整语气"
  ↓
Coordinator Bot
  ├─ 分析任务依赖
  ├─ 分配给 core-dev (数据层)
  ├─ 分配给 ai-integration (Prompt)
  └─ 分配给 ui-ux (界面)
  ↓
Worker Bots (并行开发)
  ├─ core-dev: Preferences 新增 appTones
  ├─ ai-integration: Bailian 注入 tone 参数
  └─ ui-ux: 设置界面新增语气选择器
  ↓
Coordinator 收集结果
  └─ 调用 testing bot 验证
  ↓
向你汇报
"✅ P0-2 已完成，4 个文件，115 行代码，测试通过"
```

---

## 📋 常用操作

### 1. 给 Coordinator 分配任务

在 Orca 界面中：
1. 点击 `coordinator` 工作区
2. 在聊天框输入：
   ```
   实现 V2 的 P0-1 只读选区总结与解释
   ```

### 2. 查看任务进度

```bash
orca worktree ps
```

这会显示所有工作区的状态。

### 3. 直接访问特定 Bot

如果需要直接和某个 Worker 对话：

1. 在 Orca 界面点击对应的工作区
   - `core-dev` - 核心逻辑问题
   - `ai-integration` - AI 集成问题
   - `ui-ux` - 界面问题
   - `testing` - 测试问题

2. 直接在聊天框输入任务

---

## 📖 详细文档

- **Coordinator.md** - Coordinator Bot 的职责和指令集
- **COLLABORATION.md** - 协作架构和 Bot 职责映射
- **V2_DEVELOPMENT_PLAN.md** - V2 开发计划和任务列表
- **BOT_USAGE.md** - 完整使用指南

---

## 🎯 立即开始

### 第一步：打开 Coordinator

在 Orca 应用中：
1. 找到 `shengluo` 项目
2. 点击 `coordinator` 工作区
3. 等待 agent 加载完成

### 第二步：发送第一个任务

```
你好，请阅读 Coordinator.md 了解你的职责。

现在让我们开始实现 V2 的第一个功能：
"实现 P0-1 只读选区总结与解释"

请分析任务并分配给合适的 Worker Bot。
```

### 第三步：等待完成

Coordinator 会：
1. 分析任务
2. 分配给 core-dev bot
3. 等待开发完成
4. 调用 testing bot 验证
5. 向你汇报结果

---

## ⚠️ 注意事项

1. **只和 Coordinator 对话** (90% 的场景)
   - 不要直接访问 Worker Bots
   - 让 Coordinator 处理协调工作

2. **等待测试通过**
   - 没有测试通过不算完成
   - testing bot 会自动验证

3. **真机验收需要手动**
   - 某些功能需要在真实设备上验证
   - Coordinator 会提醒你

---

## 🔧 故障排查

### 问题：工作区不存在

```bash
# 重新创建
./Scripts/init-orca-worktrees.sh
```

### 问题：Orca 界面看不到工作区

```bash
# 刷新工作区列表
orca worktree list

# 激活工作区
orca worktree activate --name coordinator
```

### 问题：Bot 卡住

```bash
# 查看所有工作区状态
orca worktree ps

# 切换到对应工作区手动检查
orca worktree activate --name core-dev
```

---

## 📊 工作区结构

```
shengluo (主工作区)
├── coordinator (协调器)
│   └── 职责：任务分配、结果汇总
│
├── core-dev (核心开发)
│   └── 职责：Recording.swift, InputTarget.swift, VoiceController.swift, Preferences.swift
│
├── ai-integration (AI 集成)
│   └── 职责：Bailian.swift, Resources/Prompts/
│
├── ui-ux (界面开发)
│   └── 职责：App.swift, SettingsView.swift, *View.swift
│
└── testing (测试验证)
    └── 职责：Tests/, Scripts/test-mac.sh
```

---

## 🎉 总结

现在你已经有：
- ✅ 5 个专用 Bot 工作区
- ✅ 完整的协作架构文档
- ✅ 自动化初始化脚本
- ✅ 清晰的使用流程

**下一步**：
打开 Orca，点击 `coordinator` 工作区，开始你的第一个任务！

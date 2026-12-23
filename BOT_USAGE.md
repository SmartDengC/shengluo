# Shengluo Bot 协作使用指南

## 快速开始

### 1. 初始化工作区

```bash
cd /Users/dengc4r/c4r_git/shengluo
./Scripts/init-orca-worktrees.sh
```

这将创建：
- ✅ `coordinator` - 主协调器工作区
- ✅ `core-dev` - 核心逻辑开发
- ✅ `ai-integration` - AI 集成开发
- ✅ `ui-ux` - 界面开发
- ✅ `testing` - 测试验证

---

## 使用模式

### 模式 A: 通过 Coordinator (推荐)

**你只和 Coordinator 对话**，它自动分配任务给 Worker Bots。

```
你："实现 P0-2 按应用调整语气"
   ↓
Coordinator: 分析任务 → 分配给 core-dev + ai-integration + ui-ux
   ↓
Worker Bots: 并行开发
   ↓
Coordinator: 收集结果 → 调用 testing 验证 → 汇报你
   ↓
你：收到完成通知 ✅
```

**优点**:
- ✅ 单一接口，简单清晰
- ✅ 自动处理依赖和协调
- ✅ 统一的质量保证

**适用场景**:
- V2 功能开发
- 跨模块任务
- 需要测试验证的功能

---

### 模式 B: 直接访问 Worker

**你直接和特定 Worker 对话**，适合专注某个模块。

```bash
# 切换到特定工作区
orca worktree switch core-dev

# 直接告诉 core-dev bot
"实现词典自动添加功能"
```

**优点**:
- ✅ 更专注，上下文更清晰
- ✅ 适合深度技术讨论
- ✅ 跳过协调层，更快

**适用场景**:
- 单一模块的复杂功能
- 调试特定问题
- 技术细节讨论

---

## 典型工作流

### 场景 1: 实现 V2 功能

**步骤**:

1. **在 Coordinator 工作区**
   ```
   你："实现 P0-1 只读选区总结与解释"
   ```

2. **Coordinator 分析并分配**
   ```
   📋 任务分析：P0-1 只读选区总结与解释
   
   🔧 涉及模块:
     - InputTarget.swift
     - VoiceController.swift
   
   👥 分配给：core-dev-bot
   
   正在分配任务...
   ✅ core-dev-bot 已接收任务
   ```

3. **等待完成**
   ```
   ⏳ 执行中... (约 2-5 分钟)
   ```

4. **收到完成通知**
   ```
   ✅ P0-1 只读选区总结与解释 - 已完成
   
   📝 变更：2 个文件，23 行代码
   🧪 测试：4/4 通过
   
   📌 验收：在 Safari 真机验证
   ```

---

### 场景 2: 批量实现多个功能

**步骤**:

```
你："连续实现 P0-1, P0-2, P0-3"
```

**Coordinator 会**:

```
📋 批量任务接收

任务队列:
  1. P0-1 只读选区总结 (core-dev)
  2. P0-2 按应用语气 (core-dev + ai-integration + ui-ux)
  3. P0-3 词典自动添加 (core-dev)

执行策略:
  - P0-1: 立即执行
  - P0-2: 等待 P0-1 完成 (有依赖)
  - P0-3: 等待 P0-1 完成 (有依赖)

开始执行...
```

---

### 场景 3: 调试问题

**步骤**:

1. **切换到相关 Worker**
   ```bash
   orca worktree switch ai-integration
   ```

2. **直接描述问题**
   ```
   "百炼 API 429 错误没有重试，帮我修复"
   ```

3. **Worker 修复并测试**
   ```
   ✅ 已添加 429 退避重试逻辑
   🧪 测试通过
   ```

---

## 常用命令

### 工作区管理

```bash
# 查看所有工作区
orca worktree list

# 切换到某个工作区
orca worktree switch coordinator
orca worktree switch core-dev
orca worktree switch ai-integration
orca worktree switch ui-ux
orca worktree switch testing

# 查看当前工作区
orca status
```

### 任务分配

```bash
# 通过 Coordinator 分配 (自动)
# 只需在 coordinator 工作区说："实现 XXX"

# 手动分配给特定 Worker
orca dispatch --to core-dev "实现 XXX 功能"
orca dispatch --to testing "运行验收清单"
```

### 查看进度

```bash
# 查看所有任务状态
orca status

# 查看特定工作区状态
orca worktree switch core-dev
orca status
```

---

## 最佳实践

### ✅ 推荐做法

1. **使用 Coordinator 作为主要接口**
   - 让 Coordinator 处理协调工作
   - 你只需关注任务结果

2. **明确任务描述**
   ```
   ✅ 好："实现 P0-2 按应用调整语气"
   ❌ 差："做个语气功能"
   ```

3. **等待测试通过**
   - 不要跳过 testing-bot 验证
   - 测试通过才算完成

4. **批量任务一次提交**
   ```
   ✅ "实现 P0-1, P0-2, P0-3"
   ❌ 分别提交三次
   ```

### ❌ 避免做法

1. **不要直接修改代码**
   - 让 Worker Bots 写代码
   - 你只负责需求和验收

2. **不要跳过测试**
   - 没有测试 = 未完成

3. **不要在多个工作区同时工作**
   - 会造成冲突
   - 让 Coordinator 协调

---

## 故障排查

### 问题 1: Worker 卡住

**症状**: 任务超过 10 分钟无响应

**解决**:
```bash
# 1. 检查状态
orca status

# 2. 切换到该工作区
orca worktree switch core-dev

# 3. 询问进度
"请汇报当前进度"

# 4. 仍无响应 → 报告 Coordinator
orca worktree switch coordinator
"core-dev bot 卡住了，请处理"
```

---

### 问题 2: 测试失败

**症状**: testing-bot 报告测试失败

**解决**:
```
Coordinator 会自动:
  1. 获取失败详情
  2. 重新分配给对应 Worker 修复
  3. 重新测试

你只需等待最终结果
```

---

### 问题 3: 工作区不存在

**症状**: `orca worktree switch xxx` 报错

**解决**:
```bash
# 重新初始化
./Scripts/init-orca-worktrees.sh
```

---

## 文件结构

```
shengluo/
├── Coordinator.md          # Coordinator Bot 指令集
├── COLLABORATION.md        # 协作架构文档
├── V2_DEVELOPMENT_PLAN.md  # V2 开发计划
├── Scripts/
│   └── init-orca-worktrees.sh  # 初始化脚本
└── Sources/
    ├── Recording.swift     # core-dev
    ├── InputTarget.swift   # core-dev
    ├── VoiceController.swift # core-dev
    ├── Preferences.swift   # core-dev
    ├── Bailian.swift       # ai-integration
    ├── App.swift           # ui-ux
    └── SettingsView.swift  # ui-ux
```

---

## 示例会话

### 完整流程示例

**你**: "开始实现 V2 的 P0 功能"

**Coordinator**:
```
📋 收到批量任务：P0 核心功能

任务分解:
  1. P0-1 只读选区总结 (core-dev, ~20 行)
  2. P0-2 按应用语气 (core-dev + ai-integration + ui-ux, ~115 行)
  3. P0-3 词典自动添加 (core-dev, ~40 行)

执行计划:
  [立即] P0-1
  [等待 P0-1] P0-2, P0-3

开始执行 P0-1...
✅ core-dev-bot 已接收任务
```

**2 分钟后...**

**Coordinator**:
```
✅ P0-1 完成

📝 变更：2 个文件，23 行
🧪 测试：4/4 通过

开始执行 P0-2...
✅ core-dev-bot 已接收任务
✅ ai-integration-bot 已接收任务
✅ ui-ux-bot 已接收任务
```

**5 分钟后...**

**Coordinator**:
```
✅ P0-2 完成

📝 变更：4 个文件，115 行
🧪 测试：6/6 通过

开始执行 P0-3...
✅ core-dev-bot 已接收任务
```

**3 分钟后...**

**Coordinator**:
```
✅ P0-3 完成

📝 变更：3 个文件，45 行
🧪 测试：5/5 通过

━━━━━━━━━━━━━━━━━━━━━━━━
🎉 P0 核心功能全部完成！

总计:
  - 9 个文件
  - 183 行代码
  - 15/15 测试通过

下一步:
  - 进行真机验收
  - 开始 P1 体验完善功能
```

**你**: "太好了，继续 P1 功能"

---

## 总结

**记住**:

1. **Coordinator 是你的唯一接口** (90% 的场景)
2. **Worker Bots 自动协作** (你不需要操心)
3. **测试通过才算完成** (质量保证)
4. **真机验收最后做** (某些功能需要手动验证)

**开始使用**:

```bash
./Scripts/init-orca-worktrees.sh
orca worktree switch coordinator

# 然后告诉 Coordinator:
"实现 P0-1 只读选区总结与解释"
```

祝你开发顺利！🚀

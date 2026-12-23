# Shengluo 项目协作架构

## 角色定义

### 🎯 Coordinator Bot (协调器)
**职责**: 任务接收、分析、拆分、分配、结果汇总
**工作区**: `coordinator` (主工作区)
**技能**: orchestration

---

## Worker Bots

### 1️⃣ core-dev-bot
**职责**: 核心业务逻辑
**文件范围**: 
- `Sources/Recording.swift`
- `Sources/InputTarget.swift`
- `Sources/VoiceController.swift`
- `Sources/Preferences.swift`
- `Sources/HotKeys.swift`

**典型任务**:
- P0-1 只读选区总结与解释
- P0-2 按应用调整语气 (核心逻辑部分)
- P0-3 词典自动添加
- P1-5 历史增强 (数据层)

---

### 2️⃣ ai-integration-bot
**职责**: AI 服务集成与 Prompt 优化
**文件范围**:
- `Sources/Bailian.swift`
- `Resources/Prompts/*.txt`

**典型任务**:
- P0-2 按应用调整语气 (Prompt 注入)
- P1-4 语言变体与多目标语言
- Prompt 外置重构
- 百炼 API 429 退避重试

---

### 3️⃣ ui-ux-bot
**职责**: 用户界面与交互体验
**文件范围**:
- `Sources/App.swift` (NSPanel 部分)
- `Sources/SettingsView.swift`
- 所有 `*View.swift` 文件

**典型任务**:
- P0-2 按应用调整语气 (设置 UI)
- P1-4 语言变体 (设置 UI)
- P1-5 历史增强 (UI 部分)
- P1-6 交互音效
- P1-7 词典 CSV 导入与搜索

---

### 4️⃣ testing-bot
**职责**: 测试与质量保证
**文件范围**:
- `Tests/*.swift`
- `Scripts/test-mac.sh`

**典型任务**:
- XCTest 单元测试补全
- V2 验收清单验证
- 自动化测试脚本
- 回归测试

---

## 协作流程

### 标准任务流

```
┌────────────────────────────────────────────┐
│ 1. 用户向 Coordinator 提交任务              │
│    "实现 P0-2 按应用调整语气"               │
└──────────────────┬─────────────────────────┘
                   │
                   ▼
┌────────────────────────────────────────────┐
│ 2. Coordinator 分析任务依赖                │
│    - 需要 core-dev-bot (数据层)            │
│    - 需要 ai-integration-bot (Prompt)      │
│    - 需要 ui-ux-bot (设置界面)             │
└──────────────────┬─────────────────────────┘
                   │
                   ▼
┌────────────────────────────────────────────┐
│ 3. 并行分配任务 (orchestration)            │
│    orca dispatch --to core-dev ...         │
│    orca dispatch --to ai-integration ...   │
│    orca dispatch --to ui-ux ...            │
└──────────────────┬─────────────────────────┘
                   │
                   ▼
┌────────────────────────────────────────────┐
│ 4. Worker Bots 独立开发                    │
│    - 各自工作区修改代码                    │
│    - 完成后汇报结果                        │
└──────────────────┬─────────────────────────┘
                   │
                   ▼
┌────────────────────────────────────────────┐
│ 5. Coordinator 收集结果                    │
│    - 合并代码变更                          │
│    - 运行 testing-bot 验证                 │
└──────────────────┬─────────────────────────┘
                   │
                   ▼
┌────────────────────────────────────────────┐
│ 6. 向用户汇报                              │
│    ✅ 完成：按应用语气功能已实现           │
│    📝 变更文件：5 个，共 180 行             │
│    ✅ 测试通过：12/12                      │
└────────────────────────────────────────────┘
```

---

## 任务分配规则

### 单一职责任务 → 单个 Worker
```
示例："实现词典 CSV 导入"
分配：ui-ux-bot (纯 UI 任务)
```

### 跨模块任务 → 多个 Worker 并行
```
示例："实现按应用调整语气"
分配:
  - core-dev-bot: Preferences 新增 appTones 字段
  - ai-integration-bot: Bailian 注入 tone 参数
  - ui-ux-bot: 设置界面新增语气选择器
```

### 需要验证的任务 → 最后调用 testing-bot
```
示例："完成 P0-1 只读选区"
流程：
  1. core-dev-bot 实现
  2. testing-bot 编写测试
  3. Coordinator 验证通过
```

---

## 使用示例

### 用户输入
```
实现 V2 的 P0-1 只读选区总结与解释
```

### Coordinator 输出
```
📋 任务分析：P0-1 只读选区总结与解释

🔧 涉及模块:
  - InputTarget.swift (拓展选区获取)
  - VoiceController.swift (处理只读选区)

👥 分配给：core-dev-bot

⏱️ 预计：~20 行改动

正在分配任务...
✅ core-dev-bot 已接收任务
等待执行结果...
```

### Worker 完成后
```
✅ core-dev-bot 完成任务

变更:
  - InputTarget.swift: +15 行 (isEditable 属性)
  - VoiceController.swift: +8 行 (只读选区分支)

测试状态：等待 testing-bot 验证
```

### Coordinator 最终汇报
```
✅ P0-1 只读选区总结与解释 - 已完成

📝 总变更：2 个文件，23 行代码
✅ 测试：testing-bot 验证通过 (4/4)
📌 验收：需在 Safari 真机验证

下一步建议：
  - 进行真机验收
  - 继续 P0-2 按应用调整语气
```

---

## 快速命令参考

```bash
# 查看工作区状态
orca worktree list

# 切换到某个 bot 工作区
orca worktree switch core-dev

# 查看任务进度
orca status

# 手动触发测试
orca dispatch --to testing "运行 V2 验收清单"
```

---

## 注意事项

1. **Coordinator 不写代码** - 只负责协调，代码由 Worker 编写
2. **Worker 独立工作** - 每个 bot 在自己的工作区修改代码
3. **测试必须通过** - testing-bot 验证后才算完成
4. **真机验收独立** - 某些功能需要用户手动验证

---

## 扩展建议

未来可以添加:
- **docs-bot**: 自动更新 README 和文档
- **release-bot**: 版本发布与构建
- **review-bot**: 代码审查与质量检查

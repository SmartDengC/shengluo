#!/bin/bash

# Shengluo Orca 工作区初始化脚本
# 创建 Coordinator 和所有 Worker Bots 的工作区

set -e

echo "🚀 初始化 Shengluo Orca 工作区结构..."

# 检查 Orca 是否可用
if ! command -v orca &> /dev/null; then
    echo "❌ 错误：找不到 orca 命令"
    echo "提示：请确保 Orca 已安装并添加到 PATH"
    exit 1
fi

# 获取项目根目录（脚本在 Scripts/ 下，需要回到项目根目录）
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_NAME="shengluo"

echo "📁 项目目录：$PROJECT_DIR"

# 创建主工作区 (Coordinator)
echo ""
echo "📦 创建 Coordinator 工作区..."
orca worktree create \
    --name coordinator \
    --agent codex \
    --prompt "你是 Shengluo 项目的 Coordinator Bot。请阅读 $PROJECT_DIR/Coordinator.md 了解你的职责。你的任务是接收用户需求，分析依赖，分配给 Worker Bots，并汇总结果。" \
    --comment "Shengluo 项目协调器 - 统一任务分配与结果汇总"

# 创建 Worker 工作区
echo ""
echo "📦 创建 core-dev 工作区..."
orca worktree create \
    --name core-dev \
    --agent codex \
    --prompt "你是 Shengluo 项目的 core-dev Bot。请阅读 $PROJECT_DIR/COLLABORATION.md 了解你的职责。你负责核心逻辑开发：Recording.swift, InputTarget.swift, VoiceController.swift, Preferences.swift。" \
    --comment "核心逻辑开发：录音、选区、回填、词典"

echo ""
echo "📦 创建 ai-integration 工作区..."
orca worktree create \
    --name ai-integration \
    --agent codex \
    --prompt "你是 Shengluo 项目的 ai-integration Bot。请阅读 $PROJECT_DIR/COLLABORATION.md 了解你的职责。你负责百炼 API 集成：Bailian.swift, Resources/Prompts/。" \
    --comment "百炼 API 集成：ASR、润色、翻译、改写"

echo ""
echo "📦 创建 ui-ux 工作区..."
orca worktree create \
    --name ui-ux \
    --agent codex \
    --prompt "你是 Shengluo 项目的 ui-ux Bot。请阅读 $PROJECT_DIR/COLLABORATION.md 了解你的职责。你负责界面开发：App.swift, SettingsView.swift, 所有 *View.swift 文件。" \
    --comment "界面交互开发：设置、历史、结果面板"

echo ""
echo "📦 创建 testing 工作区..."
orca worktree create \
    --name testing \
    --agent codex \
    --prompt "你是 Shengluo 项目的 testing Bot。请阅读 $PROJECT_DIR/COLLABORATION.md 了解你的职责。你负责测试验证：Tests/, Scripts/test-mac.sh。" \
    --comment "测试与验收：XCTest、验收清单、自动化脚本"

# 显示工作区列表
echo ""
echo "📋 工作区列表:"
orca worktree list

# 切换到 Coordinator
echo ""
echo "🔄 切换到 Coordinator 工作区..."
orca worktree switch coordinator

echo ""
echo "✅ 初始化完成!"
echo ""
echo "📖 使用说明:"
echo "  1. 你现在在 Coordinator 工作区"
echo "  2. 阅读 Coordinator.md 了解你的职责"
echo "  3. 阅读 COLLABORATION.md 了解协作架构"
echo "  4. 开始接收任务并分配给 Worker Bots"
echo ""
echo "🔧 常用命令:"
echo "  orca worktree list          # 查看所有工作区"
echo "  orca worktree switch <name> # 切换到某个工作区"
echo "  orca status                 # 查看任务状态"
echo "  orca dispatch --to <bot> \"<task>\" # 分配任务"
echo ""

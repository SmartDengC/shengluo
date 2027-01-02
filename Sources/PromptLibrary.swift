import Foundation

struct PromptLibrary: Sendable {
    enum Template: String, CaseIterable {
        case polish, translate, rewrite, ask, optimize, lookup
        case readSelection = "read-selection"
    }

    private let templates: [Template: String]

    init(directory: URL? = nil) throws {
        #if SWIFT_PACKAGE
        let bundled = Bundle.module.resourceURL
        #else
        let bundled = Bundle.main.resourceURL
        #endif
        guard let directory = directory ?? bundled?.appendingPathComponent("Prompts", isDirectory: true) else {
            throw VoiceError.missingPrompts
        }
        do {
            templates = try Dictionary(uniqueKeysWithValues: Template.allCases.map { template in
                let file = directory.appendingPathComponent(template.rawValue + ".txt")
                let text = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw VoiceError.missingPrompts }
                return (template, text)
            })
        } catch {
            throw VoiceError.missingPrompts
        }
    }

    #if os(macOS)
    func renderPolishSegment(style: TextStyle) -> String {
        render(.polish, style: style) + """

        本次用户消息是 JSON。只整理 original 字段中的口述稿。previous_original_tail 是紧邻上一段的原文末尾，
        只用于理解衔接和专名，不得整理、复述或合并到输出中。保留段内空行、列表换行和原有列表编号。
        只输出本段整理后的正文，不添加标题、段落编号、引言或总结。
        """
    }
    #endif

    func render(_ template: Template, style: TextStyle, target: TranslationLanguage? = nil,
                goal: String? = nil) -> String {
        var prompt = templates[template] ?? ""
        if let goal {
            prompt = prompt.replacingOccurrences(of: "{{target}}", with: goal)
            prompt += "\n中文采用\(style.chinese)，英文采用\(style.english)。"
        } else if let target {
            prompt = prompt.replacingOccurrences(of: "{{target}}", with: style.target(target))
        } else {
            prompt += "\n保留原语言时，中文采用\(style.chinese)，英文采用\(style.english)。"
        }
        if let tone = style.tone?.instruction.trimmingCharacters(in: .whitespacesAndNewlines), !tone.isEmpty {
            prompt += "\n应用语气偏好：" + tone
        }
        let description = style.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !description.isEmpty { prompt += "\n个人风格偏好：" + description }
        return prompt + "\n风格偏好适用于未被明确指定的表达方式，保留事实和任务要求。"
    }
}

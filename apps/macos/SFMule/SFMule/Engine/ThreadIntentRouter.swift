import Foundation

nonisolated struct IntentRouteDecision: Equatable, Sendable {
    let targetID: String
    let targetUsername: String
    let targetDisplayName: String
    let roleKey: String
    let reason: String
}

nonisolated enum ThreadIntentRouter {
    private struct Rule {
        let roleKey: String
        let reason: String
        let strongKeywords: [String]
        let mediumKeywords: [String]
    }

    private static let priorityOrder = ["engineer", "pm", "architect", "ux", "qa", "researcher", "reviewer"]

    private static let rules: [Rule] = [
        Rule(
            roleKey: "qa",
            reason: String(localized: "Testing & QA"),
            strongKeywords: [
                "sign-off", "playwright", "e2e", "smoke test", "regression test", "test plan",
                "回归测试", "跑测试", "端到端测试", "验收测试", "实测一下", "测试验收", "跑一遍测试",
            ],
            mediumKeywords: [
                "qa", "test", "tests", "testing", "verify", "verification", "regression", "reproduce",
                "测试", "验收", "回归", "复现", "用例", "实测", "检查效果", "验证一下",
            ]
        ),
        Rule(
            roleKey: "reviewer",
            reason: String(localized: "Code review & audit"),
            strongKeywords: [
                "code review", "review pr", "pr review", "security audit", "diff review", "audit code",
                "代码审查", "代码评审", "安全审计", "pr 评审", "review 一下", "审查代码", "看看改动",
            ],
            mediumKeywords: [
                "review", "audit", "diff", "inspect changes", "lgtm",
                "评审", "审查", "审计", "代码质量", "风险排查",
            ]
        ),
        Rule(
            roleKey: "ux",
            reason: String(localized: "UI & UX design"),
            strongKeywords: [
                "ui/ux", "ux design", "ui design", "wireframe", "mockup", "apple hig", "redesign",
                "界面优化", "交互优化", "重新设计界面", "页面太复杂", "交互设计", "视觉设计", "排版优化", "布局优化",
            ],
            mediumKeywords: [
                "ux", "ui", "design", "layout", "typography", "accessibility", "onboarding", "sidebar",
                "界面", "交互", "视觉", "排版", "布局", "配色", "引导页", "体验", "样式", "太丑", "藏太深",
            ]
        ),
        Rule(
            roleKey: "architect",
            reason: String(localized: "Architecture & system design"),
            strongKeywords: [
                "system design", "architecture", "module boundary", "tech spec", "mermaid", "parallel modules",
                "架构设计", "系统架构", "模块拆分", "技术方案", "目录结构", "接口边界", "并行拆解", "重构架构",
            ],
            mediumKeywords: [
                "architect", "scalability", "schema", "data flow", "dependency", "modular",
                "架构", "分层", "解耦", "数据流", "模块化",
            ]
        ),
        Rule(
            roleKey: "researcher",
            reason: String(localized: "Research & comparison"),
            strongKeywords: [
                "pros and cons", "benchmark", "competitor", "market research", "feasibility",
                "调研一下", "方案对比", "竞品分析", "技术选型", "查官方文档", "可行性调研",
            ],
            mediumKeywords: [
                "research", "compare", "comparison", "investigate", "alternative", "evaluate", "docs",
                "调研", "对比", "比较", "选型", "竞品", "查证", "资料", "可行性", "评估", "查一下",
            ]
        ),
        Rule(
            roleKey: "pm",
            reason: String(localized: "Product & planning"),
            strongKeywords: [
                "prd", "roadmap", "user story", "product spec", "mvp", "feature list",
                "产品规划", "需求文档", "需求拆解", "路线图", "功能清单", "商业化", "定价策略", "我想做一个",
            ],
            mediumKeywords: [
                "requirement", "requirements", "spec", "prioritize", "priority", "monetization", "pricing", "scope",
                "需求", "产品", "规划", "优先级", "用户场景", "目标用户",
            ]
        ),
        Rule(
            roleKey: "engineer",
            reason: String(localized: "Implementation & bug fix"),
            strongKeywords: [
                "fix bug", "bug fix", "implement", "refactor", "compile error", "build fail", "stack trace",
                "修一下", "修复", "写代码", "实现这个", "报错", "编译失败", "崩溃", "加一个功能", "改一下代码", "开始做",
            ],
            mediumKeywords: [
                "bug", "fix", "crash", "error", "exception", "code", "build", "compile", "api", "function",
                "script", "patch", "feature", "performance", "debug", "add",
                "开发", "实现", "重构", "异常", "脚本", "接口", "性能优化", "适配", "代码", "逻辑",
            ]
        ),
    ]

    static func route(
        messageBody: String,
        enabledAgents: [Member],
        configs: [AgentConfig]
    ) -> IntentRouteDecision? {
        guard !enabledAgents.isEmpty else { return nil }
        let normalized = messageBody.lowercased()
        let configByID = Dictionary(uniqueKeysWithValues: configs.map { ($0.memberID, $0) })

        var best: (member: Member, roleKey: String, reason: String, score: Int, priority: Int)?

        for (index, member) in enabledAgents.enumerated() {
            let roleKey = canonicalRoleKey(for: member, config: configByID[member.id])
            var score = 0
            var reason = String(localized: "Default lead")

            if let rule = rules.first(where: { $0.roleKey == roleKey }) {
                for kw in rule.strongKeywords where matchesKeyword(kw, in: normalized) {
                    score += 4
                }
                for kw in rule.mediumKeywords where matchesKeyword(kw, in: normalized) {
                    score += 2
                }
                if score > 0 {
                    reason = rule.reason
                }
            }

            // Direct match against custom role / display name / username (e.g. "DevOps", "Security").
            let customTerms = [member.role, member.displayName, member.username]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { $0.count >= 2 && !priorityOrder.contains($0) }
            for term in Set(customTerms) where matchesKeyword(term, in: normalized) {
                score += 5
                reason = member.role.isEmpty ? member.displayName : member.role
            }

            let prio = priorityOrder.firstIndex(of: roleKey) ?? (priorityOrder.count + index)
            if let current = best {
                if score > current.score || (score == current.score && prio < current.priority) {
                    best = (member, roleKey, reason, score, prio)
                }
            } else {
                best = (member, roleKey, reason, score, prio)
            }
        }

        guard let chosen = best else { return nil }
        let finalReason = chosen.score > 0
            ? chosen.reason
            : String(localized: "Auto-assigned default lead")
        return IntentRouteDecision(
            targetID: chosen.member.id,
            targetUsername: chosen.member.username,
            targetDisplayName: chosen.member.displayName,
            roleKey: chosen.roleKey,
            reason: finalReason
        )
    }

    static func canonicalRoleKey(for member: Member, config: AgentConfig?) -> String {
        if let preset = config?.presetID.lowercased(), priorityOrder.contains(preset) {
            return preset
        }
        let candidates = [member.role.lowercased(), member.username.lowercased()]
        for text in candidates {
            if text == "qa" || text.contains("quality") || text.contains("tester") || text.contains("测试") || text.contains("质量") {
                return "qa"
            }
            if text == "reviewer" || text.contains("review") || text.contains("audit") || text.contains("评审") || text.contains("审查") {
                return "reviewer"
            }
            if text == "architect" || text.contains("architect") || text.contains("架构") {
                return "architect"
            }
            if text == "ux" || text.contains("ux") || text.contains("designer") || text.contains("设计") || text.contains("交互") {
                return "ux"
            }
            if text == "pm" || text.contains("product") || text.contains("产品") {
                return "pm"
            }
            if text == "researcher" || text.contains("research") || text.contains("调研") || text.contains("研究") {
                return "researcher"
            }
            if text == "engineer" || text == "dev" || text.contains("engineer") || text.contains("developer") || text.contains("coder") || text.contains("工程") || text.contains("开发") {
                return "engineer"
            }
        }
        return "custom"
    }

    private static func matchesKeyword(_ keyword: String, in text: String) -> Bool {
        let kw = keyword.lowercased()
        guard !kw.isEmpty else { return false }
        let isASCII = kw.unicodeScalars.allSatisfy { $0.isASCII }
        guard isASCII else {
            return text.contains(kw)
        }
        var searchStart = text.startIndex
        while let range = text.range(of: kw, range: searchStart..<text.endIndex) {
            let leftOK: Bool = if range.lowerBound == text.startIndex {
                true
            } else {
                !isASCIIAlphaNum(text[text.index(before: range.lowerBound)])
            }
            let rightOK: Bool = if range.upperBound == text.endIndex {
                true
            } else {
                !isASCIIAlphaNum(text[range.upperBound])
            }
            if leftOK && rightOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    private static func isASCIIAlphaNum(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return (scalar.value >= 48 && scalar.value <= 57)
            || (scalar.value >= 65 && scalar.value <= 90)
            || (scalar.value >= 97 && scalar.value <= 122)
    }
}

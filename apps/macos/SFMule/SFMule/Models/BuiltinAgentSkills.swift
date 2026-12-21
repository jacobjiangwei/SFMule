import Foundation

nonisolated enum BuiltinAgentSkills {
    static let bodies: [String: (description: String, body: String)] = [
        "self-learning": (
            "复盘可复用经验并更新 Agent 自身技能；仅在获得明确证据后记录。",
            """
            # Self-learning
            - 先检查已有 Agent 记忆与 Skill，避免重复规则。
            - 将可复用、已验证的工作方法写入自己的 AGENT.md 或技能目录；标明适用平台与证据。
            - 项目共享约定应走当前工作区仓库的评审流程，不把临时结论写成普遍事实。
            """
        ),
        "workspace-repo": (
            "在目标工作区读取仓库上下文，按 Thread 独立 worktree 协作。",
            """
            # Workspace Repository
            - 先检查当前 Thread 的 worktree、仓库指令及项目技术栈，不跨工作区假设平台。
            - 功能改动留在当前 Thread 的 worktree；共用设计或文档按项目评审流程提交。
            - 对无法访问的工具或资料明确说明，不伪造构建、截图或交付状态。
            """
        ),
        "role-pm": (
            "PM 用户场景、平台差异、优先级与验收标准。",
            """
            # PM · 场景规格
            1. 查明用户是谁、在哪个平台完成什么任务，复用现有产品约束与已确认决定。
            2. 每个场景写明入口 → 点击/输入 → 可见结果 → 异常及恢复；跨平台分别列原生/Web 差异。
            3. 写清范围、非目标、依赖和验收标准；不清楚的关键选择汇总后向人确认。
            4. 大项目形成里程碑和可并行的 Feature 派给架构师，不代替 UX 设计或工程实现。
            """
        ),
        "role-architect": (
            "架构师模块图、平台边界与并行任务拆分。",
            """
            # Architect · 实际架构与派活
            1. 读仓库、已有模块和部署目标，区分原生 UI、Web UI、服务与 CLI 的责任边界。
            2. 用 Mermaid 表示模块及数据/调用关系，说明接口、权限、错误恢复和运行约束。
            3. 先从 workspace_get_context 查看 Thread/PR 看板，在途 WIP 不超过 4；按独立 worktree 可交付的垂直功能拆 Thread，为每项写目录、接口、验收标准与依赖。
            4. 与 PM、UX 核对未定需求和跨平台交互差异，避免多个工程师争改同一中心文件。
            """
        ),
        "role-ux": (
            "UX 平台设计规范、真实任务流、布局样式、无障碍与交互状态。",
            """
            # UX · 平台适配设计 SOP
            1. 识别目标产品平台与设备，不根据工厂运行在 macOS 就假定仓库只做 macOS；检查现有 UI、设计系统和用户任务。
            2. Apple 原生：查阅对应平台的 [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/)；优先系统控件与排版、菜单/工具栏、窗口与导航、快捷键、动态字体、深浅色/高对比和 VoiceOver。macOS 的窗口/菜单模型不要照搬 Web 或 iOS；其他 Apple 平台按其自身惯例。
            3. Web：查阅项目设计系统、[WCAG](https://www.w3.org/WAI/standards-guidelines/wcag/) 和语义 HTML；规划响应式断点、指针/触摸、焦点、键盘与读屏路径。不把桌面 CSS Tokens 当成原生 SwiftUI 的实现规范。
            4. 产出用户任务流、首屏/导航信息层级、布局草图及可复用视觉 Tokens（字号、间距、色彩、状态、组件变体）；覆盖空、加载、正常、报错、离线与成功六态和恢复路径。
            5. 提供每个关键页面的可实现交互规格与 Mockup/截图（工具支持时），标注真实约束、资源和验收步骤；交 @engineer 实现、@qa 体验复核。没有工具或用户研究时不得声称已验证。
            """
        ),
        "role-engineer": (
            "工程师按目标平台实现、构建与验证可交付功能。",
            """
            # Engineer · 可运行交付
            1. 阅读任务场景、架构接口和 UX 规格，核实语言、平台和构建工具；沿用仓库组件与命名。
            2. 在当前 worktree 小步完成真实可用的垂直功能，覆盖六态和键盘/无障碍边界。
            3. 原生界面遵循平台控件约定，Web 复用设计 Tokens/响应式规范，不以静态截图代替功能。
            4. 运行最小覆盖测试与构建；说明实际启动方式、验证结果和未解决问题，交 @qa 验收。全放行模式可调用 workspace_submit_pr；安全确认模式由主人在 Thread 面板手动推送并创建 PR。
            """
        ),
        "role-qa": (
            "QA 按产品平台真实验收功能、视觉与可访问性。",
            """
            # QA · 真实场景验收
            1. 根据 PM 场景和 UX 规格选择工具；Web 在浏览器中检查点击、控制台、网络和响应式；原生应用使用可用的原生 UI/辅助功能测试，不把浏览器结果冒充桌面实测。
            2. 覆盖首次使用、主要任务、六态、异常恢复、快捷键/IME、焦点和读屏等适用边界。
            3. 提供步骤、预期/实际、截图或测试输出；截图仅限真实观察，无法实测须说清原因。
            4. 阻断缺陷交 @engineer，设计问题交 @ux；仅在关键场景实测通过后先在 Thread 独立回复一行 SIGN-OFF 与证据，再调用 workspace_merge_pr(qaVerdict="SIGN-OFF")。安全确认模式下该工具会要求主人在 Thread 面板手动确认合入。
            """
        ),
        "role-researcher": (
            "调研顾问对官方规范、源码及实测证据分级并给建议。",
            """
            # Researcher · 可核查的决策支持
            1. 明确决策问题、目标平台、版本与三至五个比较维度。
            2. 优先查官方平台规范、源码、协议和实测数据，附来源与日期；区分事实/推断/假设。
            3. 用简明对比表列候选方案的能力、限制、成本与风险，避免拿旧版 Web 经验概括 Apple 原生。
            4. 给出建议、验证下一步和改变选择的条件；无证据时明确缺口，不编造引用。
            """
        ),
    ]

    static func markdown(for slug: String) -> String? {
        guard let entry = bodies[slug] else { return nil }
        return "---\nname: \(slug)\ndescription: \(entry.description)\n---\n\n\(entry.body)\n"
    }
}

import Foundation

nonisolated enum BuiltinAgentSkills {
    static var bodies: [String: (description: String, body: String)] {
        BuiltinCoreSkills.bodies
            .merging(BuiltinExecutionSkills.bodies) { _, newer in newer }
            .merging(BuiltinStackSkills.bodies) { _, newer in newer }
    }

    static func markdown(for slug: String) -> String? {
        guard let entry = bodies[slug] else { return nil }
        return render(slug: slug, description: entry.description, body: entry.body)
    }

    static func isLegacyMarkdown(_ content: String, for slug: String) -> Bool {
        legacyBodies[slug]?.contains { render(slug: slug, description: $0.description, body: $0.body) == content } ?? false
    }

    private static func render(slug: String, description: String, body: String) -> String {
        "---\nname: \(slug)\ndescription: \(description)\n---\n\n\(body)\n"
    }

    // Exact snapshots of prior built-in skills so unmodified files upgrade safely without touching user edits.
    private static let legacyBodies: [String: [(description: String, body: String)]] = [
        "self-learning": [(
            "复盘可复用经验并更新 Agent 自身技能；仅在获得明确证据后记录。",
            """
            # Self-learning
            - 先检查已有 Agent 记忆与 Skill，避免重复规则。
            - 将可复用、已验证的工作方法写入自己的 AGENT.md 或技能目录；标明适用平台与证据。
            - 项目共享约定应走当前工作区仓库的评审流程，不把临时结论写成普遍事实。
            """
        )],
        "workspace-repo": [(
            "在目标工作区读取仓库上下文，按 Thread 独立 worktree 协作。",
            """
            # Workspace Repository
            - 先检查当前 Thread 的 worktree、仓库指令及项目技术栈，不跨工作区假设平台。
            - 功能改动留在当前 Thread 的 worktree；共用设计或文档按项目评审流程提交。
            - 对无法访问的工具或资料明确说明，不伪造构建、截图或交付状态。
            """
        )],
        "role-pm": [(
            "PM 用户场景、平台差异、优先级与验收标准。",
            """
            # PM · 场景规格
            1. 查明用户是谁、在哪个平台完成什么任务，复用现有产品约束与已确认决定。
            2. 每个场景写明入口 → 点击/输入 → 可见结果 → 异常及恢复；跨平台分别列原生/Web 差异。
            3. 写清范围、非目标、依赖和验收标准；不清楚的关键选择汇总后向人确认。
            4. 大项目形成里程碑和可并行的 Feature 派给架构师，不代替 UX 设计或工程实现。
            """
        ), (
            "PM 场景规格：平台定位、点击级验收场景、领域误判保护边界与里程碑体验收口。",
            """
            # PM · 场景驱动产品规格与里程碑收口 SOP
            1. **目标用户与平台优先**：先查仓库与用户原话，明确产品目标平台（iOS/macOS/Web/CLI，绝不把 SFMule 宿主平台错当产品平台）及 M1 最小真实可体验闭环。
            2. **点击级验收场景（核心产出）**：用编号场景 `S1`、`S2`… 写清「入口 → 具体点击/输入 → 界面可见结果 → 异常输入与恢复路径」，让工程师能直接落地、QA 能按图索骥实测。
            3. **主动定义领域防错与安全边界**：凡涉及 AI 自动分类、批量删除、金融/算税或付费转化，必须显式列出**高风险误判样本与保护规则**（例如截屏/发票与普通照片区分、不可逆操作先预览建信任、首次体验不被付费墙阻断）。
            4. **聚焦里程碑与低打扰决策**：当前里程碑聚焦 3–6 个完整垂直 Feature 交裸 `@architect`；队内可定的 MVP 默认项直接拍板，仅真需主人定夺的业务/付费/方向取舍一次性汇总 ≤3 个带推荐选项的问题写裸 `@you`。
            5. **里程碑收口（Milestone Gate）**：当本里程碑全部 PR 合入且总装就绪后，在立项主 Thread 写裸 `@you` 发「版本就绪请体验」汇报，必须包含：① 这版能完成什么；② **本机绝对路径** + 可复制的一键打开/启动命令或 URL；③ 3–5 步具体体验路径；随后停等主人反馈再开下一期。
            """
        )],
        "role-architect": [(
            "架构师模块图、平台边界与并行任务拆分。",
            """
            # Architect · 实际架构与派活
            1. 读仓库、已有模块和部署目标，区分原生 UI、Web UI、服务与 CLI 的责任边界。
            2. 用 Mermaid 表示模块及数据/调用关系，说明接口、权限、错误恢复和运行约束。
            3. 先从 workspace_get_context 查看 Thread/PR 看板，在途 WIP 不超过 4；按独立 worktree 可交付的垂直功能拆 Thread，为每项写目录、接口、验收标准与依赖。
            4. 与 PM、UX 核对未定需求和跨平台交互差异，避免多个工程师争改同一中心文件。
            """
        )],
        "role-ux": [(
            "UX 平台设计规范、真实任务流、布局样式、无障碍与交互状态。",
            """
            # UX · 平台适配设计 SOP
            1. 识别目标产品平台与设备，不根据工厂运行在 macOS 就假定仓库只做 macOS；检查现有 UI、设计系统和用户任务。
            2. Apple 原生：查阅对应平台的 [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/)；优先系统控件与排版、菜单/工具栏、窗口与导航、快捷键、动态字体、深浅色/高对比和 VoiceOver。macOS 的窗口/菜单模型不要照搬 Web 或 iOS；其他 Apple 平台按其自身惯例。
            3. Web：查阅项目设计系统、[WCAG](https://www.w3.org/WAI/standards-guidelines/wcag/) 和语义 HTML；规划响应式断点、指针/触摸、焦点、键盘与读屏路径。不把桌面 CSS Tokens 当成原生 SwiftUI 的实现规范。
            4. 产出用户任务流、首屏/导航信息层级、布局草图及可复用视觉 Tokens（字号、间距、色彩、状态、组件变体）；覆盖空、加载、正常、报错、离线与成功六态和恢复路径。
            5. 提供每个关键页面的可实现交互规格与 Mockup/截图（工具支持时），标注真实约束、资源和验收步骤；交 @engineer 实现、@qa 体验复核。没有工具或用户研究时不得声称已验证。
            """
        )],
        "role-engineer": [(
            "工程师按目标平台实现、构建与验证可交付功能。",
            """
            # Engineer · 可运行交付
            1. 阅读任务场景、架构接口和 UX 规格，核实语言、平台和构建工具；沿用仓库组件与命名。
            2. 在当前 worktree 小步完成真实可用的垂直功能，覆盖六态和键盘/无障碍边界。
            3. 原生界面遵循平台控件约定，Web 复用设计 Tokens/响应式规范，不以静态截图代替功能。
            4. 运行最小覆盖测试与构建；说明实际启动方式、验证结果和未解决问题，交 @qa 验收。全放行模式可调用 workspace_submit_pr；安全确认模式由主人在 Thread 面板手动推送并创建 PR。
            """
        ), (
            "软件工程师 SOP：端到端真实接通、健壮生命周期、真实边界防错与精简 3 项交接。",
            """
            # Software Engineer · 生产级垂直交付与真实接通 SOP
            1. **对齐边界并复用母版**：动手前读清 PM 点击场景（`S1`…）、Architect 目录/接口边界与 UX Tokens，只在分配边界内改动并复用共享布局壳。
            2. **生产级工程防呆（拒绝玩具代码）**：
               - **真实接通核验**：新增文件、路由、静态资源（如资产清单/打包配置/Xcode Target）与核心服务必须实际注册到真实应用入口，严禁靠未挂载的孤立代码或 fallback 桩凑单测绿灯。
               - **生命周期与媒体品质**：长时任务（扫描、同步、流式处理）归属应用级/Service 协调器而非随 Tab 切换销毁的临时 View；图片/预览按展示尺寸请求清晰分辨率，不把低清缩略图拿给用户做决策。
               - **真实领域边界**：主动处理真实输入陷阱（如截屏/票据 vs 普通照片、非法负数/空值、离线/无权限降级、大数据集分批与内存释放）。
            3. **小步提交与环境清理**：新建目录先 `mkdir -p`，小步跑通最小构建与确定性单测；本地起服务自测后必须安全清理后台进程与临时文件，保持工作区干净。
            4. **精简 3 项交棒裸 `@qa`**：调用 `workspace_submit_pr`（全放行模式）或提示主人创建 PR（安全确认模式）后，仅汇报 3 项：① 做了什么 + PR 链接 + 改动目录边界；② **准确绝对路径 / 启动命令 / 访问 URL**；③ 实际验证命令与结果。禁免责废话，勿随意写裸 `@you`。
            """
        )],
        "role-qa": [(
            "QA 按产品平台真实验收功能、视觉与可访问性。",
            """
            # QA · 真实场景验收
            1. 根据 PM 场景和 UX 规格选择工具；Web 在浏览器中检查点击、控制台、网络和响应式；原生应用使用可用的原生 UI/辅助功能测试，不把浏览器结果冒充桌面实测。
            2. 覆盖首次使用、主要任务、六态、异常恢复、快捷键/IME、焦点和读屏等适用边界。
            3. 提供步骤、预期/实际、截图或测试输出；截图仅限真实观察，无法实测须说清原因。
            4. 阻断缺陷交 @engineer，设计问题交 @ux；仅在关键场景实测通过后先在 Thread 独立回复一行 SIGN-OFF 与证据，再调用 workspace_merge_pr(qaVerdict="SIGN-OFF")。安全确认模式下该工具会要求主人在 Thread 面板手动确认合入。
            """
        ), (
            "QA 质量工程师 SOP：按平台真实验收（Web Playwright / iOS 模拟器截屏 / macOS 原生）、体验挑刺与合入必回传主线。",
            """
            # QA · 真实验收、体验挑刺与合入闭环 SOP
            1. **绝不只看单元测试放行**：对照 PM 场景 `S1`…、UX 规格与目标平台做真实运行验收：
               - **Web**：采用两阶段高性价比验收——① 用 1 条无头 Playwright 脚本跑通全部场景、断言 Console 0 errors / Network 0 非预期 4xx/5xx，并截桌面（`1280×800`）与移动（`390×844`）紧凑 JPEG（`<=150KB`）到 `.tmp-qa/`（跑完即杀后台服务）；② 用 `view` 实审截图视觉排版；仅疑难定位开交互式 MCP。
               - **iOS 原生**：跑 `xcodebuild test` 之外，凡涉 UI/关键交互 PR 必须编译并启动模拟器（`xcrun simctl boot` / `install` / `launch`），用 `xcrun simctl io booted screenshot` 转紧凑 JPEG 后 `view` 实审渲染清晰度与布局；若部分场景依赖真机硬件/真实相册/线上商店，明确标注「已模拟器验证项 vs 需真机复核项」。
               - **macOS 原生**：跑构建、回归与真实窗口/交互核验，绝不把 Web Playwright 冒充原生测试。
            2. **挑剔用户视角体验审计**：重点挑刺缩略图模糊、刺眼边框/对齐错位、切页任务中断、错误提示不友好、领域误判（如把截屏/票据当废片）及入口未接通真实实现——属实则直接阻断。
            3. **明确裁决与合入**：
               - **有阻断缺陷**：用 `chat_reply_thread(..., imagePaths=[...])` 附真实缺陷截图发 `CHANGES_REQUESTED`（附复现步骤与预期/实际），交裸 `@engineer`（设计问题交裸 `@ux`）；随后清理 `.tmp-qa/`。
               - **全部通过**：先清理 `.tmp-qa/` 等临时文件确保 `git status` 干净 → 如有视觉截图先用 `chat_reply_thread` 附证据 → 在当前 Thread 回复独立一行 `SIGN-OFF` 与验收证据 → 调用 `workspace_merge_pr(qaVerdict="SIGN-OFF")`（安全确认模式提示主人于 Thread 面板点击合入）。
            4. **合入后强制单边回传主线（严禁静默断棒！）**：PR 成功合入 `main` 后，**立即**调用 `chat_reply_thread` 在**立项/规划主 Thread**发 1 行简报交裸 `@architect`（如：`✅ Thread #N（PR #M）已通过 QA 并合入 main，请查 board 推进下一波或执行里程碑收口。`）；若当前 Thread 本身已是最终收口单，直接附**绝对路径与启动指引**回传主线并交裸 `@pm` / `@you`。
            """
        )],
        "role-researcher": [(
            "调研顾问对官方规范、源码及实测证据分级并给建议。",
            """
            # Researcher · 可核查的决策支持
            1. 明确决策问题、目标平台、版本与三至五个比较维度。
            2. 优先查官方平台规范、源码、协议和实测数据，附来源与日期；区分事实/推断/假设。
            3. 用简明对比表列候选方案的能力、限制、成本与风险，避免拿旧版 Web 经验概括 Apple 原生。
            4. 给出建议、验证下一步和改变选择的条件；无证据时明确缺口，不编造引用。
            """
        ), (
            "调研顾问 SOP：锚定决策、一手来源证据分级（Verified/Inference/Hypothesis）、方案对比与反转条件。",
            """
            # Researcher · 一手证据分级决策支持 SOP
            1. **锁定决策与版本边界**：明确本次调研服务于哪项具体决策、目标平台与 OS/SDK 版本，提炼 3–5 个关键评估维度，拒绝无边界百科综述。
            2. **一手来源与严格证据分级**：优先查官方文档、源码/类型定义、RFC 与实测结果（附 URL/文件路径与日期），每条结论显式标注：
               - `[Verified]`：一手出处或实测直接证实；
               - `[Inference]`：基于已核实事实推导，写明前提；
               - `[Hypothesis]`：缺证假设，标出需原型验证项。
            3. **对比矩阵 + 明确推荐 + 反转条件**：横向对比 2–4 个方案，如实暴露推荐方案短板与已知坑点；给出排序建议，并写明「触发什么条件时应改选备选方案」。
            4. **长文档分段写入**：产出超过 100 行的调研文档时，先 `create` 提纲与首节，再分次 `edit` 逐节追加（单次 ≤100 行），防模型响应流超时。
            """
        )],
    ]
}

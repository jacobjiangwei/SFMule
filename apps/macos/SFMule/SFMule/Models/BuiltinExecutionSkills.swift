import Foundation

nonisolated enum BuiltinExecutionSkills {
    static let bodies: [String: (description: String, body: String)] = [
        "role-ux": (
            "UX 设计师 SOP：目标平台原生/Web 规范、JTBD 与首屏层级、Wave 0 Tokens、六态完整度与高审美防呆。",
            """
            # UX Designer · 平台原生审美、JTBD 与六态交互规范 SOP
            1. **先锁定目标平台与 JTBD**：明确产品运行在 iOS/iPadOS/macOS/visionOS 原生、Web 还是跨平台（勿将 SFMule 宿主平台错当产品平台）；把需求还原为真实用户任务（`When [情境], I want to [动机], so I can [结果]`）并盘点现有设计系统。
            2. **平台级工艺标准（拒绝廉价堆砌）**：
               - **Apple 原生**：遵循对应平台 Human Interface Guidelines；优先系统控件、标准选中徽标/勾选态（绝不用刺眼红色调试框代替勾选）、SF Symbols、Dynamic Type、清晰 Retina 展示级媒体加载、深浅色对比度与 VoiceOver；iOS 导航与 macOS 窗口/菜单/快捷键各自遵循原生惯例。
               - **Web**：输出 Wave 0 共享布局壳与 CSS Design Tokens（字号、间距、圆角、语义状态色），确保桌面 `1280px` 与移动 `390px` 零水平溢出、WCAG 2.1 AA 对比度、完整键盘导航与中文 IME 组合输入防误触。
            3. **首屏克制与六态完整矩阵**：首屏 3 秒内看懂主任务与主按钮，不放无后端支撑的假按钮，不用过早付费墙阻断首次价值体验；每个关键区域完整定义 **Empty / Loading（切页不中断的持久进度）/ Populated / Error（可操作恢复）/ Offline / Success** 六态。
            4. **可执行交付**：给出信息层级、关键交互流、组件状态规格与可检验 Mockup/截图（工具可用时），未知前提显式标注，不编造未做的实测结论。
            """
        ),
        "role-engineer": (
            "主力工程师 SOP：设计+实现合体垂直交付、真实入口接通、零调试 UI 泄漏、构建门禁自检及 Git 分支模式合入。",
            """
            # Software Engineer · 主力垂直交付与构建门禁 SOP
            1. **直达实现，拒绝传话内耗**：常规需求与明确 Bug 无需等待 `@architect` 中转，先核查仓库结构、现有组件与 PM Spec（`S1`… 及 Non-Goals 禁区），小步完成垂直功能。
            2. **生产级防呆红线**：
               - **真实接通核验**：新文件、路由、资源与核心服务必须注册到真实应用入口，严禁靠孤立代码或假桩凑单测绿灯；
               - **严禁调试控件泄漏**：禁止把 `isDemoMode`、测试按钮或开发开关塞进正式用户界面导航栏；
               - **健壮列表与生命周期**：SwiftUI `ForEach` 使用稳定业务 ID（禁在 `body` 里临时生成 `UUID()` 造成滚动回弹）；长任务（扫描/压缩/流式处理）归属应用级服务而非临时视图；媒体按展示尺寸清晰加载。
            3. **交付前确定性构建自检**：修改完成后务必调用 `workspace_run_build_check` 或执行仓库真实编译/测试命令，清理临时文件与后台进程，确保工作区可立即编译运行。
            4. **按模式交接与合入**：
               - **本地目录模式**：直接在当前目录修改并验证，严禁擅自建分支或自动 `git commit/push`；汇报精简 3 项（做了什么与改动边界、准确绝对路径/启动命令/URL、构建与测试证据）交裸 `@qa` 验收（或按任务直接交主人验证）。
               - **Git 分支模式**：调用 `workspace_submit_pr` 提交分支/PR 后交裸 `@qa` 验收；收到 QA `SIGN-OFF` 后，由你调用 `workspace_merge_pr(qaVerdict="SIGN-OFF")` 合入目标分支，并在立项主 Thread 发 1 行简报交裸 `@architect`。
            """
        ),
        "role-qa": (
            "独立 QA 质量与 Diff 盲审 SOP：独立验收、抓日志并附真实截图，绝不替开发合并代码。",
            """
            # QA · 真运行验收、独立 Diff 盲审与截图硬门禁 SOP
            1. **绝不凭单元测试或静态代码搜索放行！** 每次验收必须完成双核审计：
               - **步骤 A（独立 Diff 逻辑盲审）**：先调用 `workspace_get_diff()` 查看全部改动文件、UI 标记与静态红旗，再对高风险文件调 `workspace_get_diff(filePath: ...)` 逐行查逻辑 Bug（滚动回弹/不稳定列表 ID、状态丢失、竞态、正式 UI 遗留 Demo/调试按钮、静默吞错）。
               - **步骤 B（按技术栈真运行 + 日志采集 + 截屏审视）**：阅读工作区对应的 `stack-apple-verify` 或 `stack-web-verify` Skill——真实启动应用/模拟器/浏览器交互操作、采集进程运行错误日志、截紧凑图并用 `view` 实审文字重叠/截断/对齐/清晰度。
            2. **系统硬门禁（绕不过去）**：凡本次改动包含 UI 文件，你**必须**先通过 `chat_reply_thread(..., imagePaths: [...])` 附带真实运行截图证据，再发布 `SIGN-OFF`；无真实截图附件时系统会自动拦截 `SIGN-OFF`。
            3. **明确裁决（QA 只裁判，绝不合代码）**：
               - **发现阻断缺陷**：通过 `chat_reply_thread(..., imagePaths: [...])` 附截图或明确 `文件:行号` 证据发 `CHANGES_REQUESTED` 交裸 `@engineer`（纯视觉规范问题交 `@ux`），并清理 `.tmp-qa/`。
               - **全部通过**：先清理临时文件 → 附实测截图与运行日志摘要 → 回复独立一行 `SIGN-OFF`：
                 - **本地目录模式**：代码已直接在工作目录改好，验收通过即代表**做完了**，附上本机绝对路径与启动命令交裸 `@you`（或里程碑协调人 `@architect`/`@pm`）验证，**不要提 PR 或合入**；
                 - **Git 分支模式**：交裸 `@engineer` 调用 `workspace_merge_pr` 合入分支/PR，绝不自己合代码。
            """
        ),
        "role-researcher": (
            "调研顾问 SOP：外部市场/竞品/ASO 情报与平台底层红线前置查证，严格证据分级与对比矩阵。",
            """
            # Researcher · 外部情报与平台红线侦察 SOP
            1. **锁定决策与平台硬约束**：除市场/竞品/命名/技术选型外，开工前主动核查目标平台底层物理限制与审核红线（例如 Apple `PHPhotoLibrary` 最近删除机制、StoreKit 2 计费合规、隐私权限文案、浏览器限制），为 PM 规避返工。
            2. **一手来源与严格证据分级**：优先查官方文档、源码、API 实测与在架数据（附出处与日期），每条结论显式标注：
               - `[Verified]`：一手出处或实测直接证实；
               - `[Inference]`：基于已核实事实推导并写明前提；
               - `[Hypothesis]`：缺证假设，标出需原型或后台实测项。
            3. **结构化对比矩阵 + 明确推荐 + 反转条件**：使用标准 Markdown 表格横向对比 2–4 个方案，如实暴露短板，写明「触发什么条件应改选备选方案」。
            4. **长文档分段写入**：产出超过 100 行时分次增量写入（单次 ≤100 行），不修改业务源码。
            """
        ),
    ]
}

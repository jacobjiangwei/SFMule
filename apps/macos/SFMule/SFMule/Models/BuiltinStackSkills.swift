import Foundation

nonisolated enum BuiltinStackSkills {
    static let bodies: [String: (description: String, body: String)] = [
        "stack-apple-verify": (
            "Apple（iOS/macOS）真机模拟与日志抓取武器包：xcodebuild、Simulator 交互截屏、log stream 报错过滤与 HIG 视觉审查。",
            """
            # Apple Stack Verification SOP (iOS / macOS)
            1. **构建与单测基线**：先核实 `*.xcodeproj` / `*.xcworkspace` Scheme，运行 `xcodebuild build` / `xcodebuild test`（禁用并发测试避免模拟器争抢），确保 0 编译错误。
            2. **iOS 模拟器真实启动与样本注入**：
               - `xcrun simctl boot <UDID>` → `xcodebuild ... build` → `xcrun simctl install booted <App.app>` → `xcrun simctl launch booted <BundleID>`。
               - 涉及相册/媒体类 App 时，可用 `xcrun simctl addmedia booted <sample.jpg|mov>` 注入测试样本，杜绝空相册假通过。
            3. **实时进程日志错误采集（杜绝放走隐性报错）**：
               - 运行关键交互前后，抓取该进程日志：`xcrun simctl spawn booted log show --last 2m --predicate 'process == "<AppName>" AND (messageType == error OR messageType == fault)' --style compact`；
               - 区分系统框架噪音与业务代码异常，对业务错误/崩溃堆栈直接阻断并附原文交 `@engineer`。
            4. **真实截屏与 Apple HIG 视觉挑刺**：
               - `xcrun simctl io booted screenshot .tmp-qa/raw.png` → 用 `sips -Z 960 -s format jpeg -s formatOptions 80 .tmp-qa/raw.png --out .tmp-qa/screen.jpg` 压成 `<=150KB` 紧凑图后调用 `view` 实审；
               - 逐项核查：文字是否重叠/截断、长列表滚动是否回弹重置、缩略图是否发糊、正式导航栏是否混入 `Demo`/调试按钮；
               - 使用 `chat_reply_thread(..., imagePaths: [".tmp-qa/screen.jpg"])` 附带真实截图后再评估 `SIGN-OFF`，完事清理 `.tmp-qa/`。
            """
        ),
        "stack-web-verify": (
            "Web 真浏览器验收武器包：单脚本无头 Playwright 交互断言、Console/Network 0 报错与双视口截屏审查。",
            """
            # Web Stack Verification SOP (Playwright)
            1. **确定性构建检查**：先执行 `workspace_run_build_check` 或项目的 `typecheck` / `build` / `test`。
            2. **单脚本无头真浏览器验收**：
               - 启动本地开发/预览服务并等待端口就绪，用单条无头 Playwright 脚本走通 PM 全部点击场景；
               - 强制断言 `pageerror == 0`、`console.error == 0`、无非预期 4xx/5xx 网络失败，同时验证键盘导航与中文 IME 组合输入不误发；
               - 分别在桌面（`1280×800`）与移动（`390×844`）视口截紧凑 JPEG（`<=150KB`）到 `.tmp-qa/`，脚本退出前务必终止临时服务进程。
            3. **视觉实审与截图交证**：
               - 调用 `view` 实审截图，核查水平溢出、文字截断、对比度、按钮遮挡与假控件；
               - 通过 `chat_reply_thread(..., imagePaths: [...])` 附带真实截图证据后方准发布 `SIGN-OFF`，清理 `.tmp-qa/` 保持工作区干净。
            """
        ),
        "role-reviewer": (
            "只读代码与逻辑审计官 SOP：基于 workspace_get_diff 盲审逻辑 Bug、状态回弹、调试泄漏与安全隐患。",
            """
            # Code Reviewer · 独立只读 Diff 逻辑与安全盲审 SOP
            1. **先拿全量改动与红旗**：调用 `workspace_get_diff()` 获取改动文件清单、UI 标记与静态红旗扫描，再按风险逐文件调用 `workspace_get_diff(filePath: ...)` 审阅统一 Diff。
            2. **5 大高频致命缺陷必查清单**：
               - **UI 状态重置与滚动回弹**：SwiftUI `ForEach` 不稳定 ID / `UUID()` 放进 `body`、ViewModel 随 View 重建、列表数据源未稳定排序导致滚动跳回顶部；
               - **调试/Demo 代码混入正式界面**：正式导航栏或主路径里出现面向开发自测的 Demo 开关、硬编码假数据或跳过门禁的后门；
               - **生命周期与并发竞态**：长任务绑在临时 View/Task 上被切页取消、Actor 重入状态错乱、未取消后台进程；
               - **静默吞错与安全边界**：空 `catch`、`try?` 吞掉持久化失败、路径越界、未校验用户输入；
               - **未接通真实入口**：新增模块只被单元测试调用，未挂载到真实路由/应用入口。
            3. **精炼输出**：仅列有确凿「文件:行号 + 触发路径 + 修复建议」的高置信度缺陷，按 P0/P1 排序交裸 `@engineer` 修复；无阻断问题直接给出简明 `LGTM` 与核查文件范围。
            """
        ),
    ]
}

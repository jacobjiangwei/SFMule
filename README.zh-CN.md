<div align="center">
  <img src="docs/assets/mule.png" alt="SFMule 的小骡子吉祥物" width="180">
  <h1>SFMule</h1>
  <p><strong>好点子，一起做出来。</strong></p>
  <p>与编码 Agent 协作的原生 macOS 工作台。</p>
  <p>
    <a href="https://github.com/jacobjiangwei/SFMule/releases/latest/download/SFMule.dmg"><strong>下载 macOS 版</strong></a>
    · <a href="https://jacobjiangwei.github.io/SFMule/zh-CN/">中文官网</a>
    · <a href="https://jacobjiangwei.github.io/SFMule/zh-CN/#tour">应用导览</a>
    · <a href="#快速上手">快速上手</a>
    · <a href="#从源码构建">从源码构建</a>
    · <a href="README.md" lang="en">English</a>
  </p>
  <p>macOS 26+ · GitHub Copilot CLI · 开源</p>
</div>

---

## 认识你的编码搭档

SFMule 是一个原生 Mac 工作台：开话题给编码 Agent 派活，`@` 下一位队友，再从收件箱跟进未读和提及。

[![SFMule 的中文徒步笔记示例，包含任务、Agent 回复和话题分支](docs/assets/zh-CN/thread-workspace.webp)](https://jacobjiangwei.github.io/SFMule/zh-CN/#tour)

- **让合适的队友接手。** 给每个 Agent 分配角色和技能。用预装技能起步，也可以按 Agent 导入自己的常用流程。
- **共享原文，不必把全文塞进上下文。** 每项任务有自己的话题。各 Agent 可以接续各自的 CLI 会话，按行号读取共享的只读 Markdown 原文，只查自己需要的部分。
- **分支不是必需的。** 可以在同一个本地目录开发，也可以用 Git Worktree 隔离并行任务。两种模式都支持话题和角色分工。

SFMule 界面支持简体中文和英文，默认随 macOS 的语言偏好。要单独切换 SFMule，可在 **系统设置 → 通用 → 语言与地区 → 应用程序** 中添加 SFMule、选择语言，再重新打开应用。已有对话和 Agent 名称不会被翻译。

## 快速上手

1. 在 [GitHub Releases](https://github.com/jacobjiangwei/SFMule/releases/latest) 下载 `SFMule.dmg`，打开后把 SFMule 拖到「应用程序」。需要 macOS 26 或更新版本。
2. [安装 GitHub Copilot CLI](https://docs.github.com/zh/copilot/how-tos/copilot-cli/install-copilot-cli) 并登录。打开 SFMule，确认 CLI 状态，再选择默认模型和权限策略。
3. 输入 Git 仓库地址来使用托管 Worktree，或者选择本地目录直接协作。
4. 选好初始 Agent。预设角色自带通用技能和角色技能；可在 **「指令 / 扩展」** 中按 Agent 从 GitHub 仓库、`SKILL.md` 链接或本地路径导入额外技能。完成设置后，新建话题并 @ 队友。

**注意权限：** 逐项审批策略会请求确认；允许全部策略会把 `--allow-all` 传给 CLI。请选择合适的策略。

## 协作方式

新建话题，写清要求和验收标准，@ 此刻需要行动的队友。回复和交接都留在话题里；回来时，按「未读」或「@我」找需要处理的事。对话、Agent 活动和工作区文件留在 Mac 上。SFMule 调用本机的 Copilot CLI，本身不是模型服务商；设置中列出的其他 CLI 尚未启用。

## 为什么是骡子？

骡子踏实、耐走，是适合一起走远路的搭档。小骡子想表达同一件事：有人一起，工作更好做。🫏

## 从源码构建

用 Xcode 27.2 或更新版本打开 `apps/macos/SFMule/SFMule.xcodeproj`，运行 `SFMule` scheme。也可在终端运行未签名构建和 Agent 会话检查：

```sh
bash apps/macos/SFMule/Tests/run-agent-sessions.sh
```

官网由 GitHub Pages 从 `main` 的 `/docs` 发布。可打开 [`docs/zh-CN/index.html`](docs/zh-CN/index.html) 本地预览。

维护者可参阅[发布指南](docs/releasing.md)。项目使用 [MIT 许可证](LICENSE)。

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

把项目、对话和编码 Agent 放在一个 Mac 工作台里。为每项任务开一条话题，@ 合适的搭档，在同一处看回复、跟进进度。

[![SFMule 的中文徒步笔记示例，包含任务、Agent 回复和话题分支](docs/assets/zh-CN/thread-workspace.webp)](https://jacobjiangwei.github.io/SFMule/zh-CN/#tour)

- **集中查看话题。** 收件箱汇总话题、未读动态和 @ 提及。
- **并行任务互不打扰。** Git 工作区里的每条新话题都有独立的 Worktree 和分支。
- **工作区保存在本机。** 对话、Agent 活动和工作区文件留在 Mac 上，应用调用你本机的 CLI。
- **自己选队友。** 设置时选择 Agent 角色与模型，之后也能增删或调整。

SFMule 界面支持简体中文和英文，默认随 macOS 的语言偏好。要单独切换 SFMule，可在 **系统设置 → 通用 → 语言与地区 → 应用程序** 中添加 SFMule、选择语言，再重新打开应用。已有对话和 Agent 名称不会被翻译。

## 快速上手

1. 在 [GitHub Releases](https://github.com/jacobjiangwei/SFMule/releases/latest) 下载 `SFMule.dmg`，打开后把 SFMule 拖到「应用程序」。需要 macOS 26 或更新版本。
2. [安装 GitHub Copilot CLI](https://docs.github.com/zh/copilot/how-tos/copilot-cli/install-copilot-cli) 并登录。打开 SFMule，确认 CLI 状态，再选择默认模型和权限策略。
3. 输入 Git 仓库地址来使用托管 Worktree，或者选择本地目录直接协作。
4. 选好初始 Agent、完成设置，再新建话题。用 `@pm` 或 `@engineer` 叫队友参与。

**注意权限：** 逐项审批策略会请求确认；允许全部策略会把 `--allow-all` 传给 CLI。请选择合适的策略。

## 协作方式

Agent 共用同一份只读 Markdown 对话记录。在 Git 工作区，每条话题使用独立的 Worktree；在本地目录模式，则直接使用选中的目录。SFMule 调用本机的 Copilot CLI，本身不是模型服务商；设置中列出的其他 CLI 尚未启用。

## 为什么是骡子？

骡子踏实、耐走，是适合一起走远路的搭档。小骡子想表达同一件事：有人一起，工作更好做。🫏

## 从源码构建

用 Xcode 27.2 或更新版本打开 `apps/macos/SFMule/SFMule.xcodeproj`，运行 `SFMule` scheme。也可在终端运行未签名构建和 Agent 会话检查：

```sh
bash apps/macos/SFMule/Tests/run-agent-sessions.sh
```

官网由 GitHub Pages 从 `main` 的 `/docs` 发布。可打开 [`docs/zh-CN/index.html`](docs/zh-CN/index.html) 本地预览。

维护者可参阅[发布指南](docs/releasing.md)。项目使用 [MIT 许可证](LICENSE)。

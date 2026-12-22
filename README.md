<div align="center">
  <img src="docs/assets/mule.png" alt="The SFMule pack mule mascot" width="180">
  <h1>SFMule</h1>
  <p><strong>Good work, carried together.</strong></p>
  <p>A native macOS workspace for collaborating with coding agents.</p>
  <p>
    <a href="https://github.com/jacobjiangwei/SFMule/releases/latest/download/SFMule.dmg"><strong>Download for macOS</strong></a>
    · <a href="https://jacobjiangwei.github.io/SFMule/">Website</a>
    · <a href="https://jacobjiangwei.github.io/SFMule/#tour">App tour</a>
    · <a href="README.zh-CN.md" lang="zh-Hans">简体中文</a>
    · <a href="#quick-start">Quick start</a>
    · <a href="#how-it-works">How it works</a>
    · <a href="#build-from-source">Build from source</a>
  </p>
  <p>macOS 26+ · GitHub Copilot CLI · Open source</p>
</div>

---

## Meet your coding crew

SFMule brings your repository, conversations, and coding agents into one native Mac workspace. Instead of juggling separate sessions, start a thread, bring the right agents into the conversation, and follow the work in context.

[![SFMule's English Trail Notes demo with a coding task, agent replies, and the thread's Git branch](docs/assets/en/thread-workspace.webp)](https://jacobjiangwei.github.io/SFMule/#tour)

- **A place to talk.** Find conversations in the thread inbox and mention agents when you need them.
- **Room to work in parallel.** In Git workspaces, new threads get their own worktree and branch.
- **Your workspace, on your Mac.** SFMule keeps conversations, agent activity, and workspace files locally and runs your local CLI.
- **A team that fits.** Choose agent roles and models during setup; add or configure agents later.

SFMule's interface supports English and Simplified Chinese and follows your macOS language preferences. To use a different language just for SFMule, add it under **System Settings → General → Language & Region → Applications**, then reopen the app. Existing conversation text and agent names are unchanged.

## Quick start

1. Download `SFMule.dmg` from [Releases](https://github.com/jacobjiangwei/SFMule/releases/latest), open it, and drag SFMule into Applications. Requires macOS 26 or later.
2. [Install GitHub Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/install-copilot-cli) and sign in. Open SFMule and follow the CLI check, model, and permission-policy steps.
3. Enter a Git repository URL to use managed worktrees, or select a local folder to work in place.
4. Choose your initial agents, finish setup, and start a thread. Mention a teammate to involve them.

**Permissions matter:** the approval policy asks for confirmation; the allow-all policy passes `--allow-all` to the CLI. Choose the policy that fits your workflow.

## How it works

```text
Git repository or local folder  →  SFMule workspace  →  thread inbox  →  agents collaborate
```

The inbox shows threads, unread activity, and mentions. Agents share a read-only Markdown view of each conversation. In Git workspaces, each thread gets its own worktree. SFMule hosts your local Copilot CLI; it is not itself a model provider. Other providers shown in setup are not yet enabled.

## Why a mule?

A mule is a dependable companion for the long haul. Our little pack mule is a reminder that good work is easier to carry together. 🫏

## Build from source

Open `apps/macos/SFMule/SFMule.xcodeproj` in Xcode 27.2 or later and run the `SFMule` scheme. For an unsigned local build and agent-session checks:

```sh
bash apps/macos/SFMule/Tests/run-agent-sessions.sh
```

The [website](https://jacobjiangwei.github.io/SFMule/) is served by GitHub Pages from `main` → `/docs`. Open [`docs/index.html`](docs/index.html) to preview it locally.

For maintainers: see [Publishing a release](docs/releasing.md). Source code is licensed under the [MIT License](LICENSE).

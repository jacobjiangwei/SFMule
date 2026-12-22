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

SFMule is a Mac workspace for assigning work to coding agents and following it in a thread inbox. Start a thread, `@mention` the agent who should act next, and use Unread and Mentions to catch up.

[![SFMule's English Trail Notes demo with a coding task, agent replies, and the thread's Git branch](docs/assets/en/thread-workspace.webp)](https://jacobjiangwei.github.io/SFMule/#tour)

- **Hand off to a specialist.** Give each agent a role and the skills it needs. Presets cover common workflows, and you can import additional skills per agent.
- **Share the source, not the whole context window.** Keep each task in its own thread. Each agent can resume its own CLI session and use line references to read the relevant parts of the shared, read-only Markdown transcript.
- **Use the folder setup you need.** Share one local folder or choose Git mode to isolate parallel tasks with worktrees. Neither roles nor threads require a branch.

SFMule's interface supports English and Simplified Chinese and follows your macOS language preferences. To use a different language just for SFMule, add it under **System Settings → General → Language & Region → Applications**, then reopen the app. Existing conversation text and agent names are unchanged.

## Quick start

1. Download `SFMule.dmg` from [Releases](https://github.com/jacobjiangwei/SFMule/releases/latest), open it, and drag SFMule into Applications. Requires macOS 26 or later.
2. [Install GitHub Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/install-copilot-cli) and sign in. Open SFMule and follow the CLI check, model, and permission-policy steps.
3. Enter a Git repository URL to use managed worktrees, or select a local folder to work in place.
4. Choose your initial agents. Presets ship with shared and role-specific skills. Use **Instructions / Extensions** to import additional skills for each agent from a GitHub repository, a `SKILL.md` URL, or a local path. Finish setup and start a thread with an `@mention`.

**Permissions matter:** the approval policy asks for confirmation; the allow-all policy passes `--allow-all` to the CLI. Choose the policy that fits your workflow.

## How it works

```text
Git repository or local folder  →  SFMule workspace  →  thread inbox  →  agents collaborate
```

Open a thread with a request and acceptance criteria. Mention the agent you want to act now, and keep replies and handoffs in that thread. When you return, use Unread or Mentions to find what needs attention. SFMule keeps conversations, agent activity, and workspace files on your Mac and hosts your local Copilot CLI; it is not itself a model provider. Other providers shown in setup are not yet enabled.

## Why a mule?

A mule is a dependable companion for the long haul. Our little pack mule is a reminder that good work is easier to carry together. 🫏

## Build from source

Open `apps/macos/SFMule/SFMule.xcodeproj` in Xcode 27.2 or later and run the `SFMule` scheme. For an unsigned local build and agent-session checks:

```sh
bash apps/macos/SFMule/Tests/run-agent-sessions.sh
```

The [website](https://jacobjiangwei.github.io/SFMule/) is served by GitHub Pages from `main` → `/docs`. Open [`docs/index.html`](docs/index.html) to preview it locally.

For maintainers: see [Publishing a release](docs/releasing.md). Source code is licensed under the [MIT License](LICENSE).

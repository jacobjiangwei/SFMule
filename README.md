# SFMule

SFMule is a native macOS workspace for collaborating with coding agents. It keeps agent conversations, activity and project worktrees on your Mac.

## Install

Download `SFMule.dmg` from [Releases](https://github.com/jacobjiangwei/SFMule/releases/latest), open it, and drag SFMule into Applications. Requires macOS 26 or later. To use Copilot agents, install and sign in to [GitHub Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/install-copilot-cli) before following the in-app setup.

## Build from source

Open `apps/macos/SFMule/SFMule.xcodeproj` in Xcode 27.2 or later and run the `SFMule` scheme. For an unsigned local build and agent-session checks:

```sh
bash apps/macos/SFMule/Tests/run-agent-sessions.sh
```

For maintainers: see [Publishing a release](docs/releasing.md). Source code is licensed under the [MIT License](LICENSE).

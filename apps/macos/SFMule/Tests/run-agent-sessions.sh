#!/bin/bash
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
derived="${1:-/private/tmp/sfmule-session-regression-build}"
arch="$(uname -m)"
xcodebuild -project "$project/SFMule.xcodeproj" -scheme SFMule -configuration Debug \
  -destination "platform=macOS,arch=$arch" -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO build -quiet
products="$derived/Build/Products/Debug"
objects="$derived/Build/Intermediates.noindex/SFMule.build/Debug/SFMule.build/Objects-normal/$arch"
args=()
while IFS= read -r -d '' object; do args+=("$object"); done < <(
  find "$objects" -name '*.o' ! -name MyApp.o ! -name SFMule.o -print0
)
swiftc -parse-as-library -swift-version 6 -target "$arch-apple-macos26.0" \
  -enable-upcoming-feature NonisolatedNonsendingByDefault \
  -I "$products" -I "$derived/SourcePackages/checkouts/Yams/Sources/CYaml/include" \
  "$project/Tests/AgentSessionRegression.swift" "$project/Tests/AgentUsageRegression.swift" \
  "$project/Tests/MessageInteractionRegression.swift" "$project/Tests/CopilotWorkbenchRegression.swift" \
  "$project/Tests/EmailThreadRegression.swift" "$project/Tests/ProviderContractRegression.swift" "${args[@]}" \
  "$products/Yams.o" "$products/CYaml.o" "$products/MermaidLayout.o" "$products/MermaidRender.o" \
  -lsqlite3 -o "$derived/agent-session-regression"
fixture="$(mktemp -d "${TMPDIR:-/tmp/}sfmule-session-fixture.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
chmod +x "$project/Tests/FakeCopilot.py"
"$derived/agent-session-regression" "$fixture" "$project/Tests/FakeCopilot.py"

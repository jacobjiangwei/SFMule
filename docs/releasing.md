# Publishing a release

Run **Release macOS** in GitHub Actions from the reviewed default branch.
The workflow builds SFMule using Xcode 27.2, signs the App and DMG with
Developer ID, submits the DMG to Apple for notarization, staples and validates
the ticket, then publishes `SFMule.dmg` and its SHA-256 checksum. Failure before
verification stops the workflow without publishing.

## One-time setup

In the repository settings, create a GitHub Actions environment named
`release`. Restrict it to the default branch and require a reviewer when
possible. Protect the default branch from unreviewed changes. Add these
environment secrets in GitHub; never put their values in Git or workflow files:

| Secret | Value |
|---|---|
| `DEVELOPER_ID_P12_BASE64` | Base64-encoded password-protected PKCS#12 containing the Developer ID Application certificate and its private key |
| `DEVELOPER_ID_P12_PASSWORD` | Password of that PKCS#12 |
| `ASC_KEY_BASE64` | Base64-encoded App Store Connect team API private key (`.p8`) authorized for notarization |
| `ASC_KEY_ID` | App Store Connect API key ID |
| `ASC_ISSUER_ID` | App Store Connect API issuer ID |

Use the Apple team that owns the Developer ID identity. GitHub-hosted runners
import the certificate into a temporary Keychain and remove it after the job.
Forks and pull requests do not receive release credentials.

## Each release

Update the Xcode project's marketing version (`X.Y.Z`) and build number, verify
the changes, then dispatch the workflow. The tag is `vX.Y.Z`, derived from the
built app. A published version is never overwritten; bump the version for a new
build. The site's stable download URL is
`https://github.com/jacobjiangwei/SFMule/releases/latest/download/SFMule.dmg`.

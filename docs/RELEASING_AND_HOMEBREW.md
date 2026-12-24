# Releasing ClearSpace & Homebrew Distribution

ClearSpace uses a single version source ([VERSION](../VERSION) and `ClearSpaceVersion.current` in [ClearSpaceVersion.swift](../Sources/ClearSpaceCore/Models/ClearSpaceVersion.swift)) and an automated GitHub Release workflow ([.github/workflows/release.yml](../.github/workflows/release.yml)).

## Release Checklist

1. **Bump version numbers together**:
   - Update `VERSION` (e.g., `0.4.2`).
   - Update `ClearSpaceVersion.current` in `Sources/ClearSpaceCore/Models/ClearSpaceVersion.swift`.
   - Move/add release notes in `CHANGELOG.md`.
2. **Verify locally**:
   ```bash
   make test
   bash scripts/build_app.sh
   codesign -dvvv build/ClearSpace.app
   ```
   `SafetyAuditTests` automatically verifies that `VERSION` matches `ClearSpaceVersion.current`, zero permanent deletion APIs exist in `Sources/`, and `.trashItem(` is isolated to `SafeTrashExecutor.swift`.
3. **Commit and tag**:
   ```bash
   git add -A
   git commit -m "chore: release v0.4.2"
   git tag v0.4.2
   git push origin main --tags
   ```
4. **Automated GitHub Release**:
   - Pushing a `v*` tag triggers `.github/workflows/release.yml` on `macos-15`.
   - It verifies the tag matches `VERSION`, runs all Swift & Python tests, builds `ClearSpace.app` + `ClearSpaceMCP`, creates `ClearSpace-<ver>-macos-arm64.zip`, `ClearSpaceMCP-<ver>-macos-arm64.tar.gz`, and `SHA256SUMS.txt`, and publishes the GitHub Release.
   - You can also run it manually via **Actions → Release → Run workflow**.

## Optional Apple Developer ID Signing & Notarization (CS-18)

Without signing secrets, releases use ad-hoc signing (`codesign --force --deep --sign -`), which binds `CFBundleIdentifier` and `Info.plist` but triggers Gatekeeper warnings on downloaded copies.

To produce signed and notarized releases, add these GitHub Actions repository secrets:

| Secret | Purpose |
| :--- | :--- |
| `APPLE_DEVELOPER_ID_CERT_P12` | Base64-encoded `.p12` Developer ID Application certificate |
| `APPLE_DEVELOPER_ID_CERT_PASSWORD` | Password for the `.p12` archive |
| `APPLE_SIGNING_IDENTITY` | Optional explicit identity string (auto-detected if omitted) |
| `APPLE_ID` | Apple ID email for `notarytool` |
| `APPLE_TEAM_ID` | 10-character Apple Developer Team ID |
| `APPLE_APP_SPECIFIC_PASSWORD` | App-specific password for `notarytool` |

You can also sign and notarize locally using:

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="your-notary-profile" \
bash scripts/build_app.sh
```

## Optional Homebrew Tap Automation

See [packaging/homebrew/README.md](../packaging/homebrew/README.md) for creating `masitild/homebrew-tap` and configuring the `HOMEBREW_TAP_TOKEN` secret so `.github/workflows/release.yml` updates `Casks/clearspace.rb` and `Formula/clearspace.rb` with exact SHA-256 digests automatically on every release.

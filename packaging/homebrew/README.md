# Homebrew Tap Templates for ClearSpace

These templates power distribution via a personal Homebrew Tap (`masitild/homebrew-tap`):

- [Casks/clearspace.rb](Casks/clearspace.rb) — installs `ClearSpace.app` into `/Applications`
- [Formula/clearspace.rb](Formula/clearspace.rb) — installs the strictly read-only `ClearSpaceMCP` binary as `clearspace-mcp`

## One-Time Tap Setup

1. Create a public GitHub repository named `masitild/homebrew-tap`.
2. Copy `Casks/clearspace.rb` and `Formula/clearspace.rb` into the tap repo, preserving directory layout.
3. *(Optional)* To enable automatic tap updates on every `v*` release tag, create a fine-grained Personal Access Token with **Contents: Read and write** on `masitild/homebrew-tap` and save it as the `HOMEBREW_TAP_TOKEN` secret in `masitild/ClearSpace`.

## Installing via Homebrew

```bash
brew tap masitild/tap

# GUI app (ClearSpace.app)
brew install --cask clearspace

# Read-only MCP server (clearspace-mcp)
brew install clearspace
```

## Updating

```bash
brew update
brew upgrade --cask clearspace
brew upgrade clearspace
```

> **Note on checksums**: Before publishing your first release, replace `sha256 :no_check` in `Casks/clearspace.rb` and uncomment/set `sha256` in `Formula/clearspace.rb` using `dist/SHA256SUMS.txt` (or let `.github/workflows/release.yml` update both automatically when `HOMEBREW_TAP_TOKEN` is configured).

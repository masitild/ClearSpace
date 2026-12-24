class Clearspace < Formula
  desc "Read-only MCP server for ClearSpace macOS disk space analysis"
  homepage "https://github.com/masitild/ClearSpace"
  url "https://github.com/masitild/ClearSpace/releases/download/v0.4.1/ClearSpaceMCP-0.4.1-macos-arm64.tar.gz"
  version "0.4.1"
  # sha256 "REPLACE_WITH_SHA256_FROM_RELEASE"
  license "MIT"

  depends_on :macos
  depends_on arch: :arm64

  def install
    bin.install "ClearSpaceMCP" => "clearspace-mcp"
  end

  def caveats
    <<~EOS
      clearspace-mcp is strictly read-only and uses an isolated snapshot store by default:
        ~/Library/Application Support/ClearSpace/mcp-snapshots

      Set CLEARSPACE_MCP_SHARE_APP_SNAPSHOTS=1 in your MCP client env only if you want
      the LLM client to read snapshots created by ClearSpace.app.
    EOS
  end

  test do
    req = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}'
    output = pipe_output(bin/"clearspace-mcp", "#{req}\n")
    assert_match "clearspace-mcp", output
  end
end

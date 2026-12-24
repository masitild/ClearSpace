import Foundation

#if canImport(Darwin)
import Darwin
#endif

@main
struct ClearSpaceMCPMain {
    static func main() async {
        let server = MCPServer()
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                continue
            }

            guard let data = trimmed.data(using: .utf8) else {
                writeError("Invalid UTF-8 input")
                continue
            }

            let request: JSONRPCRequest
            do {
                request = try decoder.decode(JSONRPCRequest.self, from: data)
            } catch {
                let errResp = JSONRPCResponse.failure(
                    id: .null,
                    code: -32700,
                    message: "Parse error: \(error.localizedDescription)"
                )
                writeResponse(errResp, encoder: encoder)
                continue
            }

            if let response = await server.handleRequest(request) {
                writeResponse(response, encoder: encoder)
            }
        }
    }

    private static func writeResponse(_ response: JSONRPCResponse, encoder: JSONEncoder) {
        guard let data = try? encoder.encode(response),
              let jsonLine = String(data: data, encoding: .utf8)
        else {
            writeError("Failed to encode JSON-RPC response")
            return
        }
        FileHandle.standardOutput.write(Data((jsonLine + "\n").utf8))
        fflush(stdout)
    }

    private static func writeError(_ message: String) {
        FileHandle.standardError.write(Data("[clearspace-mcp] \(message)\n".utf8))
        fflush(stderr)
    }
}

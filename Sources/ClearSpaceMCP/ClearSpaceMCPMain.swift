import Foundation

#if canImport(Darwin)
import Darwin
#endif

@main
struct ClearSpaceMCPMain {
    static func main() async {
        #if canImport(Darwin)
        signal(SIGPIPE, SIG_IGN)
        #endif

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

            let rawValue: JSONValue
            do {
                rawValue = try decoder.decode(JSONValue.self, from: data)
            } catch {
                let errResp = JSONRPCResponse.failure(
                    id: .null,
                    code: -32700,
                    message: "Parse error: \(error.localizedDescription)"
                )
                if !writeResponse(errResp, encoder: encoder) {
                    return
                }
                continue
            }

            let request: JSONRPCRequest
            switch validateRequest(rawValue) {
            case .success(let req):
                request = req
            case .failure(let errResp):
                if !writeResponse(errResp, encoder: encoder) {
                    return
                }
                continue
            }

            if let response = await server.handleRequest(request) {
                if !writeResponse(response, encoder: encoder) {
                    return
                }
            }
        }
    }

    private enum ValidationResult {
        case success(JSONRPCRequest)
        case failure(JSONRPCResponse)
    }

    private static func validateRequest(_ raw: JSONValue) -> ValidationResult {
        guard case .object(let dict) = raw else {
            return .failure(.failure(id: .null, code: -32600, message: "Invalid Request: expected JSON object"))
        }

        // Validate optional id field if present (must be string or integer, never null/bool/float/array/object).
        let requestID: JSONValue?
        if let rawID = dict["id"] {
            switch rawID {
            case .string, .int:
                requestID = rawID
            default:
                return .failure(.failure(id: .null, code: -32600, message: "Invalid Request: 'id' must be a string or integer"))
            }
        } else {
            requestID = nil
        }

        guard let version = dict["jsonrpc"]?.stringValue, version == "2.0" else {
            return .failure(.failure(id: requestID ?? .null, code: -32600, message: "Invalid Request: 'jsonrpc' must be \"2.0\""))
        }

        guard let method = dict["method"]?.stringValue, !method.isEmpty else {
            return .failure(.failure(id: requestID ?? .null, code: -32600, message: "Invalid Request: 'method' must be a non-empty string"))
        }

        let params: JSONValue?
        if let rawParams = dict["params"] {
            switch rawParams {
            case .object:
                params = rawParams
            case .null:
                params = nil
            default:
                return .failure(.failure(id: requestID ?? .null, code: -32600, message: "Invalid Request: 'params' must be an object"))
            }
        } else {
            params = nil
        }

        return .success(JSONRPCRequest(jsonrpc: version, id: requestID, method: method, params: params))
    }

    @discardableResult
    private static func writeResponse(_ response: JSONRPCResponse, encoder: JSONEncoder) -> Bool {
        let payload: Data
        if let data = try? encoder.encode(response),
           let jsonLine = String(data: data, encoding: .utf8)
        {
            payload = Data((jsonLine + "\n").utf8)
        } else {
            writeError("Failed to encode JSON-RPC response")
            let fallback = JSONRPCResponse.failure(id: response.id, code: -32603, message: "Internal error: failed to encode response")
            guard let fallbackData = try? encoder.encode(fallback),
                  let fallbackLine = String(data: fallbackData, encoding: .utf8)
            else {
                return true
            }
            payload = Data((fallbackLine + "\n").utf8)
        }

        do {
            try FileHandle.standardOutput.write(contentsOf: payload)
            return true
        } catch {
            return false
        }
    }

    private static func writeError(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data("[clearspace-mcp] \(message)\n".utf8))
    }
}

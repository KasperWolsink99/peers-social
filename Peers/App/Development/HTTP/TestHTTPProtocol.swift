#if DEBUG
import Foundation

struct TestHTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
}

struct TestHTTPFailure: Error {
    let status: Int
    let code: String
    let message: String
}

struct TestHTTPResponse {
    let status: Int
    let body: Data
    var headers: [String: String] = [:]

    static func json<T: Encodable>(_ value: T, status: Int = 200) throws -> Self {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            // Date uses floating-point seconds; round away representation noise.
            try container.encode(Int64((date.timeIntervalSince1970 * 1_000).rounded()))
        }
        encoder.outputFormatting = [.sortedKeys]
        return Self(status: status, body: try encoder.encode(value))
    }

    static func failure(_ error: TestHTTPFailure) -> Self {
        struct ErrorBody: Encodable {
            struct Detail: Encodable { let code: String; let message: String }
            let error: Detail
        }
        // This payload contains only strings, so JSON encoding cannot fail.
        return try! json(ErrorBody(error: .init(code: error.code, message: error.message)),
                         status: error.status)
    }

    var bytes: Data {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 201: reason = "Created"
        case 400: reason = "Bad Request"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 408: reason = "Request Timeout"
        case 409: reason = "Conflict"
        case 411: reason = "Length Required"
        case 413: reason = "Content Too Large"
        case 415: reason = "Unsupported Media Type"
        case 417: reason = "Expectation Failed"
        case 431: reason = "Request Header Fields Too Large"
        case 503: reason = "Service Unavailable"
        default: reason = "Internal Server Error"
        }
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: application/json; charset=utf-8\r\n"
        head += "Content-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        return Data((head + "\r\n").utf8) + body
    }
}

/// A deliberately small HTTP/1.x subset for local test clients. One request per
/// connection, Content-Length bodies only; TCP reads may split anywhere.
struct TestHTTPRequestParser {
    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 12 * 1024 * 1024
    private var buffer = Data()
    private var head: (method: String, path: String, headers: [String: String], length: Int)?

    mutating func append(_ data: Data) throws -> TestHTTPRequest? {
        buffer.append(data)
        if head == nil {
            guard let separator = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > Self.maxHeaderBytes { throw oversizedHeaders() }
                return nil
            }
            guard separator.upperBound <= Self.maxHeaderBytes else { throw oversizedHeaders() }
            guard let text = String(data: buffer[..<separator.lowerBound], encoding: .utf8) else {
                throw malformed()
            }
            let lines = text.components(separatedBy: "\r\n")
            let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: false)
            guard requestLine.count == 3,
                  requestLine[2] == "HTTP/1.1" || requestLine[2] == "HTTP/1.0",
                  requestLine[1].hasPrefix("/"),
                  !requestLine[1].contains("#") else { throw malformed() }
            var headers: [String: String] = [:]
            let tokenCharacters = CharacterSet(charactersIn:
                "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { throw malformed() }
                let name = String(line[..<colon])
                guard !name.isEmpty, name.unicodeScalars.allSatisfy(tokenCharacters.contains) else {
                    throw malformed()
                }
                let key = name.lowercased()
                guard headers[key] == nil else { throw malformed() }
                let value = String(line[line.index(after: colon)...])
                    .trimmingCharacters(in: .whitespaces)
                guard !value.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 9 }) else {
                    throw malformed()
                }
                headers[key] = value
            }
            guard requestLine[2] != "HTTP/1.1" || headers["host"]?.isEmpty == false else {
                throw malformed()
            }
            guard headers["transfer-encoding"] == nil else {
                throw TestHTTPFailure(status: 400, code: "unsupported_transfer_encoding",
                                      message: "Use Content-Length; chunked requests are not supported.")
            }
            guard headers["expect"] == nil else {
                throw TestHTTPFailure(status: 417, code: "unsupported_expectation",
                                      message: "Send the body without an Expect header.")
            }
            let method = String(requestLine[0])
            guard !method.isEmpty, method.unicodeScalars.allSatisfy(tokenCharacters.contains) else {
                throw malformed()
            }
            if method == "POST", headers["content-length"] == nil {
                throw TestHTTPFailure(status: 411, code: "length_required",
                                      message: "POST requests require Content-Length.")
            }
            let rawLength = headers["content-length"] ?? "0"
            guard !rawLength.isEmpty, rawLength.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                  let length = Int(rawLength) else { throw malformed() }
            guard length <= Self.maxBodyBytes else {
                throw TestHTTPFailure(status: 413, code: "body_too_large",
                                      message: "The JSON body exceeds 12 MiB.")
            }
            head = (method, String(requestLine[1]), headers, length)
            buffer = Data(buffer[separator.upperBound...])
        }
        guard let head, buffer.count >= head.length else { return nil }
        // Extra bytes belong to another request; the connection will be closed.
        return TestHTTPRequest(method: head.method, path: head.path, headers: head.headers,
                               body: Data(buffer.prefix(head.length)))
    }

    private func malformed() -> TestHTTPFailure {
        TestHTTPFailure(status: 400, code: "malformed_http", message: "Malformed HTTP request.")
    }

    private func oversizedHeaders() -> TestHTTPFailure {
        TestHTTPFailure(status: 431, code: "headers_too_large", message: "Headers exceed 16 KiB.")
    }
}
#endif

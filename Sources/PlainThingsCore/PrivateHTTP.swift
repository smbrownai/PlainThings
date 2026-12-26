import Foundation

public enum PrivateHTTP {
    public static let session = ChatGPTAPI.secureSession()

    public static func data(for request: URLRequest, session: URLSession = PrivateHTTP.session,
                            limit: Int = 20 * 1024 * 1024) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard response.expectedContentLength <= Int64(limit) else { throw PlainError("Response too large.") }
        var data = Data()
        for try await byte in bytes {
            if data.count % 16384 == 0 { try Task.checkCancellation() }
            guard data.count < limit else { throw PlainError("Response too large.") }
            data.append(byte)
        }
        try Task.checkCancellation()
        return (data, response)
    }
}

extension FileHandle {
    func boundedRead(limit: Int) throws -> Data {
        var result = Data()
        while result.count <= limit {
            try Task.checkCancellation()
            guard let part = try read(upToCount: min(65536, limit + 1 - result.count)), !part.isEmpty else { return result }
            result.append(part)
        }
        throw PlainError("File exceeds the supported size.")
    }
}

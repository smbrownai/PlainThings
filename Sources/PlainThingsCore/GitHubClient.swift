import Foundation
import CryptoKit

public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}
public struct SystemHTTPTransport: HTTPTransport {
    public init() {}
    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await PrivateHTTP.data(for: request, limit: 30 * 1024 * 1024)
        guard let http = response as? HTTPURLResponse else { throw PlainError("Invalid HTTP response.") }
        return (data, http)
    }
}
public struct RemoteText: Sendable { public var text: String; public var binding: RemoteBinding }
public struct GistSummary: Decodable, Sendable, Identifiable {
    public var id: String
    public var description: String?
    public var files: [String: GistFile]
    public var `public`: Bool
    public var truncated: Bool?
    public var displayName: String {
        if let title = description?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        return files.keys.sorted().first ?? id
    }
}
public struct RemoteDestination: Sendable, Equatable {
    public var name: String
    public var visibility: String
    public init(name: String, visibility: String) { self.name = name; self.visibility = visibility }
}
public struct GistFile: Decodable, Sendable {
    public var filename: String
    public var content: String?
    public var truncated: Bool?
    public var raw_url: String?
    public var size: Int?
}

public struct GitHubClient: Sendable {
    let token: String
    let transport: any HTTPTransport
    public init(token: String, transport: any HTTPTransport = SystemHTTPTransport()) { self.token = token; self.transport = transport }
    public static func digest(_ text: String) -> String { LibraryCipher.digest(Data(text.utf8)) }
    private func endpoint(_ path: [String], query: [URLQueryItem] = []) throws -> URL {
        var url = URL(string: "https://api.github.com")!
        for part in path { url.appendPathComponent(part) }
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query }
        guard let result = parts.url else { throw PlainError("Invalid GitHub destination.") }
        return result
    }
    private func send(_ path: [String], method: String = "GET", body: [String: Any]? = nil,
                      query: [URLQueryItem] = [], raw: Bool = false, fresh: Bool = true) async throws -> Data {
        guard !token.isEmpty else { throw PlainError("Add a GitHub personal access token in Settings → Connections.") }
        var request = URLRequest(url: try endpoint(path, query: query))
        request.httpMethod = method; request.timeoutInterval = 60
        if fresh { request.cachePolicy = .reloadIgnoringLocalCacheData; request.setValue("no-cache", forHTTPHeaderField: "Cache-Control") }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(raw ? "application/vnd.github.raw+json" : "application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("PlainThings", forHTTPHeaderField: "User-Agent")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        try Task.checkCancellation()
        let (data, response) = try await transport.data(for: request)
        try Task.checkCancellation()
        guard (200..<300).contains(response.statusCode) else { throw HTTPFailure(status: response.statusCode) }
        guard data.count <= 30 * 1024 * 1024 else { throw PlainError("The GitHub response exceeds the supported size.") }
        return data
    }
    public func test() async throws -> String {
        let data = try await send(["user"])
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return object?["login"] as? String ?? "Connected"
    }
    public func destination(for binding: RemoteBinding, newGistPublic: Bool = false) async throws -> RemoteDestination {
        if binding.kind == .gist {
            if binding.gistID.isEmpty { return .init(name: "New Gist", visibility: newGistPublic ? "Public" : "Secret / unlisted (anyone with the link can read it)") }
            let remote = try await gist(binding.gistID)
            return .init(name: "Gist \(remote.id)", visibility: remote.public ? "Public" : "Secret / unlisted (anyone with the link can read it)")
        }
        _ = try repoPath(binding)
        let parts = binding.repository.split(separator: "/").map(String.init)
        let data = try await send(["repos"] + parts)
        guard let repository = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let isPrivate = repository["private"] as? Bool else { throw PlainError("GitHub did not report the repository's visibility. Nothing was uploaded.") }
        let visibility = repository["visibility"] as? String ?? (isPrivate ? "private" : "public")
        return .init(name: repository["full_name"] as? String ?? binding.repository, visibility: visibility.capitalized)
    }
    // GitHub Contents API revisions are Git blob IDs, including the loose-object header.
    private static func blobID(_ data: Data) -> String {
        var hash = Insecure.SHA1()
        hash.update(data: Data("blob \(data.count)\0".utf8))
        hash.update(data: data)
        return hash.finalize().hexString
    }
    private func repoPath(_ binding: RemoteBinding) throws -> [String] {
        let parts = binding.repository.split(separator: "/").map(String.init)
        let file = binding.path.split(separator: "/").map(String.init)
        guard parts.count == 2, !file.isEmpty, !file.contains(".."), !binding.branch.isEmpty else {
            throw PlainError("Enter owner/repository, a branch, and a file path.")
        }
        return ["repos"] + parts + ["contents"] + file
    }
    public func readRepository(_ binding: RemoteBinding) async throws -> RemoteText {
        let path = try repoPath(binding)
        let query = [URLQueryItem(name: "ref", value: binding.branch)]
        let data = try await send(path, query: query)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["type"] as? String == "file", let sha = object["sha"] as? String else { throw PlainError("Choose a regular text file, not a directory or submodule.") }
        guard (object["size"] as? Int ?? 0) <= TextFiles.maximumBytes else { throw PlainError("Remote files must be 10 MiB or smaller.") }
        let textData: Data
        if object["encoding"] as? String == "base64", let value = object["content"] as? String,
           let decoded = Data(base64Encoded: value, options: .ignoreUnknownCharacters) { textData = decoded }
        else {
            textData = try await send(path, query: query, raw: true)
            let recheck = try await send(path, query: query)
            let current = try JSONSerialization.jsonObject(with: recheck) as? [String: Any]
            guard current?["sha"] as? String == sha else { throw PlainError("The remote file changed during download. Try importing again.") }
        }
        guard Self.blobID(textData) == sha else { throw PlainError("The downloaded bytes did not match the requested Git revision.") }
        var linked = binding; linked.version = sha
        return RemoteText(text: try TextFiles.decode(textData), binding: linked)
    }
    public func writeRepository(text: String, binding: RemoteBinding, message: String) async throws -> RemoteBinding {
        let path = try repoPath(binding)
        guard text.utf8.count <= TextFiles.maximumBytes, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PlainError("Provide a commit message and keep the file at 10 MiB or smaller.")
        }
        do {
            let existing = try await readRepository(binding)
            guard !binding.version.isEmpty, existing.binding.version == binding.version else { throw HTTPFailure(status: 409) }
        } catch let error as HTTPFailure where error.status == 404 && binding.version.isEmpty { /* explicit create */ }
        var body: [String: Any] = ["message": message, "content": Data(text.utf8).base64EncodedString(), "branch": binding.branch]
        if !binding.version.isEmpty { body["sha"] = binding.version }
        let result = try await send(path, method: "PUT", body: body)
        let object = try JSONSerialization.jsonObject(with: result) as? [String: Any]
        guard let content = object?["content"] as? [String: Any], let sha = content["sha"] as? String, sha == Self.blobID(Data(text.utf8)),
              (content["path"] as? String)?.utf8.elementsEqual(binding.path.utf8) == true else {
            throw PlainError("GitHub accepted the write but did not confirm the requested file and revision. Import the remote file before retrying.")
        }
        var updated = binding; updated.version = sha; return updated
    }
    public func listGists(page: Int = 1) async throws -> [GistSummary] {
        try JSONDecoder().decode([GistSummary].self, from: await send(["gists"], query: [.init(name: "per_page", value: "100"), .init(name: "page", value: String(page))]))
    }
    public func gist(_ id: String, fresh: Bool = true) async throws -> GistSummary {
        guard !id.isEmpty, id.allSatisfy({ $0.isHexDigit }) else { throw PlainError("Enter a valid Gist ID.") }
        let result = try JSONDecoder().decode(GistSummary.self, from: await send(["gists", id], fresh: fresh))
        guard result.id.lowercased() == id.lowercased() else { throw PlainError("Unexpected Gist identity.") }
        guard result.truncated != true else { throw PlainError("GitHub truncated this Gist's file listing. It cannot be safely opened or updated here; use a smaller Gist.") }
        return result
    }
    public func readGist(id: String, filename: String, fresh: Bool = true) async throws -> RemoteText {
        let gist = try await gist(id, fresh: fresh)
        guard let file = gist.files[filename], file.filename.utf8.elementsEqual(filename.utf8) else { throw PlainError("That file no longer exists in the Gist.") }
        guard (file.size ?? 0) <= TextFiles.maximumBytes else { throw PlainError("Gist files must be 10 MiB or smaller.") }
        let text: String
        if file.truncated == true {
            guard let raw = file.raw_url, let url = URL(string: raw), url.scheme == "https", url.host == "gist.githubusercontent.com", url.user == nil, url.password == nil, url.port == nil else {
                throw PlainError("GitHub returned an unsupported raw-file address.")
            }
            var request = URLRequest(url: url); request.timeoutInterval = 60 // No credentials sent to raw hosts.
            if fresh { request.cachePolicy = .reloadIgnoringLocalCacheData; request.setValue("no-cache", forHTTPHeaderField: "Cache-Control") }
            try Task.checkCancellation()
            let (data, response) = try await transport.data(for: request)
            try Task.checkCancellation()
            guard response.statusCode == 200 else { throw HTTPFailure(status: response.statusCode) }
            text = try TextFiles.decode(data)
        } else {
            guard let content = file.content else { throw PlainError("GitHub did not include the file content. Try importing again.") }
            text = try TextFiles.decode(Data(content.utf8))
        }
        return RemoteText(text: text, binding: .init(kind: .gist, path: filename, gistID: id, version: Self.digest(text)))
    }
    private func verify(_ result: GistSummary, id: String, filename: String, text: String) async throws {
        guard !id.isEmpty, result.id == id, let file = result.files[filename],
              file.filename.utf8.elementsEqual(filename.utf8) else { throw PlainError("Could not verify the uploaded Gist file.") }
        if file.truncated == true || file.content == nil {
            let remote = try await readGist(id: id, filename: filename)
            if remote.text.utf8.elementsEqual(text.utf8) { return }
        } else if file.content?.utf8.elementsEqual(text.utf8) == true { return }
        throw PlainError("GitHub returned different text. Check the Gist before retrying.")
    }
    public func createGist(text: String, filename: String, description: String, isPublic: Bool) async throws -> RemoteBinding {
        guard !filename.isEmpty, !filename.contains("/"), text.utf8.count <= TextFiles.maximumBytes else { throw PlainError("Provide a filename and text at most 10 MiB long.") }
        let data = try await send(["gists"], method: "POST", body: ["description": description, "public": isPublic, "files": [filename: ["content": text]]])
        let created = try JSONDecoder().decode(GistSummary.self, from: data)
        guard created.public == isPublic else { throw PlainError("Check the new Gist visibility on GitHub.") }
        try await verify(created, id: created.id, filename: filename, text: text)
        return .init(kind: .gist, path: filename, gistID: created.id, version: Self.digest(text))
    }
    public func updateGist(text: String, binding: RemoteBinding) async throws -> RemoteBinding {
        guard text.utf8.count <= TextFiles.maximumBytes else { throw PlainError("Gist files must be 10 MiB or smaller.") }
        let current = try await readGist(id: binding.gistID, filename: binding.path)
        guard current.binding.version == binding.version else { throw HTTPFailure(status: 409) }
        // Gist REST has no documented compare-and-swap write: this is a preflight check, not an atomic lock.
        let response = try await send(["gists", binding.gistID], method: "PATCH", body: ["files": [binding.path: ["content": text]]])
        try await verify(JSONDecoder().decode(GistSummary.self, from: response), id: binding.gistID, filename: binding.path, text: text)
        var updated = binding; updated.version = Self.digest(text); return updated
    }
}

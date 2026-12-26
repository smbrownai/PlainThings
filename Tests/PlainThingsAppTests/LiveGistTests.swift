import XCTest
import PlainThingsCore
@testable import PlainThings

private struct FreshGistTransport: HTTPTransport {
    let session: URLSession
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request; request.cachePolicy = .reloadIgnoringLocalCacheData; request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data,response) = try await session.data(for:request)
        guard let http = response as? HTTPURLResponse else { throw PlainError("Invalid live response") }; return (data,http)
    }
}
@MainActor final class LiveGistTests: XCTestCase {
    func testApprovedSyntheticCreateDescriptionListingReadAndDeletion() async throws {
        guard ProcessInfo.processInfo.environment["PLAINTHINGS_LIVE_GIST"] == "user-approved" else {
            throw XCTSkip("Opt-in temporary secret Gist create/list/read/delete needs user authorization.")
        }
        let token = try Keychain.read(.githubGist)
        guard !token.isEmpty else { throw XCTSkip("Save a GitHub Gist token in Settings → Connections before the authorized live check.") }
        let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
        let client = GitHubClient(token: token, transport: FreshGistTransport(session: session)), suffix = UUID().uuidString
        let description = "Plain Things 1.9.5 temporary verification \(suffix)"
        let filename = "plain-things-verification.txt", text = "Synthetic local-history release verification. No user notes.\n\(suffix)"
        if ProcessInfo.processInfo.environment["PLAINTHINGS_LIVE_GIST_CLEANUP_CHECK"] == "1" {
            var complete = false
            for page in 1...100 {
                let list = try await client.listGists(page:page)
                guard !list.contains(where: { $0.description?.hasPrefix("Plain Things 1.9.5 temporary verification ") == true }) else { throw PlainError("A temporary verification Gist is still listed; cleanup needs attention.") }
                if list.count < 30 { complete = true; break }
            }
            guard complete else { throw PlainError("Cleanup catalog scan exceeded its bound.") }
            if let output=ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
                let path=URL(fileURLWithPath:output).appendingPathComponent("live-gist.json")
                var report=try JSONSerialization.jsonObject(with:Data(contentsOf:path)) as! [String:Any]
                report["complete_catalog_has_no_test_gists"] = true
                try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:path)
                try JSONSerialization.data(withJSONObject:["phase":"deleted-and-404-verified","synthetic":true]).write(to:URL(fileURLWithPath:output).appendingPathComponent("live-gist-progress.json"))
            }
            return
        }
        var pendingID: String?
        func remove(_ id: String) async throws {
            var request = URLRequest(url: URL(string: "https://api.github.com/gists/\(id)")!)
            request.httpMethod = "DELETE"; request.timeoutInterval = 30
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
            request.setValue("PlainThings", forHTTPHeaderField: "User-Agent")
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, [204,404].contains(http.statusCode) else { throw PlainError("Temporary test Gist cleanup needs retry: \(id)") }
        }
        do {
            let binding = try await client.createGist(text: text, filename: filename, description: description, isPublic: false)
            pendingID = binding.gistID
            if let output=ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
                try JSONSerialization.data(withJSONObject:["gist_id":binding.gistID,"phase":"created","synthetic":true]).write(to:URL(fileURLWithPath:output).appendingPathComponent("live-gist-progress.json"))
            }
            let gist = try await client.gist(binding.gistID)
            guard !gist.public, gist.description == description, gist.displayName == description else { throw PlainError("Live Gist visibility/description check failed.") }
            let list = try await client.listGists(page: 1)
            guard list.contains(where: { $0.id == binding.gistID && $0.displayName == description }) else { throw PlainError("Live Gist listing check failed.") }
            let downloaded = try await client.readGist(id: binding.gistID, filename: filename)
            guard downloaded.text == text else { throw PlainError("Live synthetic Gist content did not match.") }
            try await remove(binding.gistID); pendingID = nil
            var gone = false
            for _ in 0..<6 {
                do { _ = try await client.gist(binding.gistID) }
                catch let failure as HTTPFailure { if failure.status == 404 { gone = true; break }; throw failure }
                try await Task.sleep(for:.seconds(1))
            }
            guard gone else { throw PlainError("Deletion accepted; read-back still visible after cache-bypassing retries.") }
            if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
                let report: [String: Any] = ["status":"passed", "version":"1.9.5", "secret_create":"passed", "description":"passed", "readable_listing":"passed", "synthetic_content_read":"passed", "delete_and_404":"passed", "gist_id":binding.gistID, "production_buffer_uploaded":false, "credential_recorded":false]
                try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:output).appendingPathComponent("live-gist.json"))
            }
        } catch {
            if let id = pendingID { try await remove(id) }
            throw error
        }
    }
}

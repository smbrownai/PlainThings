import Foundation

public enum GistPullDisposition: Sendable, Equatable { case unchanged, ready, conflict, matching }
public struct GistPullReview: Sendable, Identifiable {
    public let id = UUID()
    public let source: NoteBuffer
    public let remote: RemoteText
    public let disposition: GistPullDisposition
    public var canApply: Bool { disposition == .ready || disposition == .matching }
    public init(source: NoteBuffer, remote: RemoteText) throws {
        guard let link = source.remote, link.kind == .gist, remote.binding.kind == .gist,
              !link.gistID.isEmpty, link.gistID == remote.binding.gistID, link.path == remote.binding.path else {
            throw PlainError("Choose this buffer’s linked Gist and file before pulling changes.")
        }
        guard link.version.count == 64, link.version.allSatisfy({ $0.isHexDigit }),
              remote.binding.version == GitHubClient.digest(remote.text) else {
            throw PlainError("The linked Gist has no verified baseline. Import its file as a new buffer to establish a safe link.")
        }
        self.source = source; self.remote = remote
        if remote.binding.version == link.version { disposition = .unchanged }
        else if source.text.utf8.elementsEqual(remote.text.utf8) { disposition = .matching }
        else if GitHubClient.digest(source.text) == link.version { disposition = .ready }
        else { disposition = .conflict }
    }
    public func updatedBuffer() throws -> NoteBuffer {
        guard canApply, var link = source.remote else { throw PlainError("Local edits conflict with the Gist. Import its file as a new buffer instead.") }
        var updated = source
        let changed = !source.text.utf8.elementsEqual(remote.text.utf8)
        if changed { updated.text = remote.text }
        updated.touch(content: changed)
        link.version = remote.binding.version; link.localContentRevision = updated.contentRevision
        updated.remote = link; return updated
    }
}

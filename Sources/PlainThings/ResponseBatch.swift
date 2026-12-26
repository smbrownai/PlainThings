import Foundation
import PlainThingsCore

struct ResponseBatch {
    private(set) var message: UUID?
    private(set) var replace = false
    private(set) var complete = false
    private(set) var text = ""

    mutating func accept(_ event: AIEvent, for id: UUID) {
        message = id
        switch event {
        case .text(let delta): text += delta
        case .snapshot(let snapshot):
            replace = true
            text = snapshot
        case .completed: complete = true
        }
    }
}

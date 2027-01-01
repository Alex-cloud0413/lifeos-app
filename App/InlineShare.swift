import Foundation

#if !DAYLINE_LOCAL
extension DaylineStore {
    /// Resolve an extension's snapshot ID against the current record and append
    /// to the latest rich body. The request ID is stable through interruptions.
    func consumeImageShare(_ capture: SharedCapture) throws {
        let requestID = "share-" + capture.id
        let markers = try InlineImages.shared.ingestShare(capture.notes)
        if let target = capture.targetID, let task = projection.records[target],
           task.kind == "task", !projection.isHidden(task) {
            let existing = RichDocument.read(task["richNotes"].string ?? "", plain: task.notes)
            let text = NSMutableAttributedString(attributedString: existing)
            if text.length > 0 { text.append(NSAttributedString(string: "\n")) }
            text.append(RichDocument.read("", plain: markers))
            let (notes, rich) = RichDocument.serialized(text)
            try execute(AgentRequest(command: "task.update", id: target, requestID: requestID,
                                     expectedRevision: task.revision,
                                     fields: ["notes": .string(notes), "richNotes": .string(rich)]))
        } else {
            try execute(AgentRequest(command: "task.add", requestID: requestID,
                                     fields: ["title": .string(capture.title), "notes": .string(markers)]))
        }
    }
}
#endif

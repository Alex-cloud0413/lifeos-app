import AppKit
import CloudKit
import Foundation

extension Notification.Name {
    static let daylineOpenTask = Notification.Name("dayline.openTask")
}

@main struct EditorSmoke {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        verifyPreviewBackoff()
        let fm = FileManager.default
        let run = fm.temporaryDirectory.appendingPathComponent("LifeOS-body-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: run, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: run) }
        setenv("LIFEOS_PREVIEW_DATA_DIR", run.path, 1)
        let vault = InlineImages.shared
        func png(red: Bool) -> Data {
            let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(CGColor(red: red ? 1 : 0, green: 0, blue: red ? 0 : 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        }
        let first = png(red: true), second = png(red: false)
        precondition(first != second)
        let value = NSMutableAttributedString(string: "开头\n结尾", attributes: [.font: NSFont.boldSystemFont(ofSize: 18)])
        _ = try RichDocument.insert([first, second], into: value, at: NSRange(location: 3, length: 0))
        let (plain, rich) = RichDocument.serialized(value)
        let imageIDs = vault.identifiers(plain)
        precondition(imageIDs.count == 2 && Set(imageIDs).count == 2)
        let example = ChangeEvent(id: "fixture", actor: "test", clock: 1, createdAt: Date(),
            changes: [Change(entity: "task:fixture", fields: ["notes": .string(plain)])])
        let previews = vault.previewsForDelivery([example], previous: [])
        precondition(Set(previews.keys) == Set(imageIDs))
        precondition(vault.previewsForDelivery([example], previous: [example]).isEmpty)
        let incoming = UUID().uuidString
        vault.receivePreviews([incoming: Data("bad".utf8)])
        precondition(vault.preview(incoming) == nil)
        vault.receivePreviews([incoming: first])
        precondition(vault.preview(incoming) == nil)  // PNG is not an inline JPEG
        let quick = previews[imageIDs[0]]!
        vault.receivePreviews([incoming: quick])
        precondition(vault.preview(incoming) == quick)
        let missing = "![图片](lifeos-image://\(incoming))"
        do {
            _ = try vault.archive([missing])
            fatalError("provisional thumbnail must not count as an original")
        } catch let error as CommandError { precondition(error.code == "missing_image") }
        try vault.restore([incoming: second])
        precondition(vault.preview(incoming) == previews[imageIDs[1]])
        print("PASS provisional JPEG, invalid data, no resending, full thumbnail replacement and archive isolation")
        try verifyReferences(vault, plain: plain)
        precondition(plain.hasPrefix("开头\n![图片](") && plain.hasSuffix("\n结尾"))
        let saved = try vault.archive([plain])
        precondition(saved[imageIDs[0]] == first && saved[imageIDs[1]] == second)
        for id in imageIDs {
            let url = try await vault.original(id)
            precondition(url.path.hasPrefix(run.path))
            try fm.removeItem(at: url)
        }
        try vault.restore(saved)
        try await vault.downloadAll([plain])
        let restored = RichDocument.read(rich, plain: plain)
        precondition(restored.string == value.string)
        precondition(restored.attribute(.attachment, at: 3, effectiveRange: nil) != nil)
        precondition(NSFontManager.shared.traits(of: restored.attribute(.font, at: 0, effectiveRange: nil) as! NSFont).contains(.boldFontMask))
        precondition(restored.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .labelColor)
        let dark = NSAppearance(named: .darkAqua)!
        dark.performAsCurrentDrawingAppearance {
            let foreground = restored.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor
            precondition(foreground.usingColorSpace(.sRGB)!.redComponent > 0.8)
        }
        let linked = NSMutableAttributedString(string: "测试链接", attributes: [.link: URL(string: "https://example.com")!])
        let linkBody = RichDocument.serialized(linked)
        let reread = RichDocument.read(linkBody.1, plain: linkBody.0)
        precondition(reread.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .linkColor)
        precondition(reread.attribute(.link, at: 0, effectiveRange: nil) != nil)
        let (roundtrip, _) = RichDocument.serialized(restored)
        precondition(roundtrip == plain)
        precondition(vault.preview(imageIDs[0]) != nil)
        do {
            _ = try vault.importImage(Data("not an image".utf8))
            fatalError("invalid image accepted")
        } catch let error as CommandError {
            precondition(error.code == "invalid_image")
        }
        let sample = NSMutableAttributedString(string: "**粗体**")
        let range = RichDocument.markdown(in: sample, at: NSRange(location: 6, length: 0))
        precondition(sample.string == "粗体" && range?.location == 2)
        let shared = SharedCapture(title: "照片", notes: "images:" + imageIDs.joined(separator: ","), targetID: "task:sample")
        let encoded = try JSONEncoder().encode(shared)
        let share = try JSONDecoder().decode(SharedCapture.self, from: encoded)
        precondition(share.targetID == "task:sample" && share.notes == shared.notes)
        try concurrentEditing(plain: plain, rich: rich)
        print("PASS image order, mixed body, RTF formatting, dynamic dark-mode contrast, link color, thumbnails, archive, offline originals, invalid input rejection, markdown and share target serialization")
    }
    static func verifyPreviewBackoff() {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let missing = CKError(.unknownItem)
        let noField = CommandError("missing_preview", "pending")
        var first = InlinePreviewRetry()
        var other = InlinePreviewRetry()
        for seconds in [1, 2, 4, 8] {
            let failure: Error = seconds == 1 ? missing : noField
            let delay = first.failed(failure, fetchingPreview: true, foreground: true, now: now)
            precondition(delay == seconds && first.earliest == now.addingTimeInterval(Double(seconds)))
            precondition(other.earliest < now)
        }
        precondition(first.failed(missing, fetchingPreview: true, foreground: true, now: now) == nil)
        precondition(first.earliest == now.addingTimeInterval(30))
        precondition(other.failed(noField, fetchingPreview: true, foreground: true, now: now) == 1)
        for (error, fetching, foreground, delay): (Error, Bool, Bool, Double) in [
            (missing, false, true, 30), (missing, true, false, 30),
            (CKError(.networkUnavailable), true, true, 30),
            (CKError(.permissionFailure), true, true, 30),
            (CKError(.unknownItem, userInfo: [CKErrorRetryAfterKey: 42.0]), true, true, 42),
            (CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 65.0]), true, true, 65)
        ] {
            var retry = InlinePreviewRetry()
            precondition(retry.failed(error, fetchingPreview: fetching, foreground: foreground, now: now) == nil)
            precondition(retry.earliest == now.addingTimeInterval(delay))
        }
        print("PASS independent thumbnail retry windows, bounded backoff, background, uploads, network and server delays")
    }
    @MainActor static func verifyReferences(_ vault: InlineImages, plain: String) throws {
        func body(_ notes: String) -> Change {
            Change(entity: "task:sample", fields: ["notes": .string(notes)])
        }
        let remote = "![图片](lifeos-image://\(UUID().uuidString))"
        let unknown = "![图片](lifeos-image://\(UUID().uuidString))"
        let history = [
            ChangeEvent(actor: "phone", clock: 1, changes: [body(remote)]),
            ChangeEvent(actor: "phone", clock: 2, changes: [body("已删除原图标记")])
        ]
        let local = ChangeEvent(actor: "mac", clock: 3, changes: [body(plain)])
        try vault.validateReferences(in: local, history: [])
        let offline = ChangeEvent(actor: "mac", clock: 4, changes: [body(remote + plain + remote)])
        try vault.validateReferences(in: offline, history: history)
        let batch = ChangeEvent(actor: "mac", clock: 5, changes: [body(plain), body(remote + unknown)])
        do {
            try vault.validateReferences(in: batch, history: history)
            fatalError("unknown image reference accepted")
        } catch let error as CommandError {
            precondition(error.code == "unknown_image")
        }
        print("PASS local originals, offline historical references, invalid image token rejection in a batch")
    }
    @MainActor static func concurrentEditing(plain: String, rich: String) throws {
        // A real but never-shown AppKit window can hold the first responder.
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 280),
                             styleMask: [.titled], backing: .buffered, defer: true)
        let editor = NSTextView(frame: panel.contentView!.bounds)
        panel.contentView = editor
        editor.string = "开头\n结尾"
        editor.setSelectedRange(NSRange(location: 3, length: 2))
        precondition(panel.makeFirstResponder(editor))
        precondition(panel.firstResponder === editor)
        precondition(RichDocument.receive(plain, rich: rich, in: editor, pending: false))
        precondition(panel.firstResponder === editor)
        precondition((editor.string as NSString).substring(with: editor.selectedRange()) == "结尾")
        precondition(RichDocument.serialized(editor.attributedString()).0 == plain)
        let selected = editor.selectedRange()
        precondition(!RichDocument.receive("pending", rich: "", in: editor, pending: true))
        precondition(editor.selectedRange() == selected)
        let emoji = "👩🏽‍💻"
        precondition(RichDocument.preservedSelection(NSRange(location: 0, length: 2), from: "文字", to: emoji + "文字") ==
                     NSRange(location: emoji.utf16.count, length: 2))
        editor.setMarkedText("shi", selectedRange: NSRange(location: 3, length: 0), replacementRange: selected)
        let mark = editor.markedRange()
        precondition(editor.hasMarkedText())
        precondition(!RichDocument.receive("远端改动", rich: "", in: editor, pending: false))
        precondition(editor.hasMarkedText() && editor.markedRange() == mark)
        editor.insertText("是", replacementRange: mark)
        precondition(!editor.hasMarkedText())
        let local = RichDocument.serialized(editor.attributedString())
        precondition(local.0.hasSuffix("是"))
        precondition(InlineImages.shared.identifiers(local.0).count == 2)

        var projection = Projection()
        func apply(_ request: AgentRequest, actor: String) throws {
            let prepared = try Commands.prepare(request, projection: projection, actor: actor)
            if let event = prepared.event { projection.apply(event) }
        }
        try apply(AgentRequest(command: "task.add", requestID: "base", fields: [
            "title": .string("并发测试"), "notes": .string(plain), "richNotes": .string(rich)
        ]), actor: "mac")
        let id = "task:base"
        let editingBase = projection.records[id]!.bodyRevision
        try apply(AgentRequest(command: "task.update", id: id, fields: ["notes": .string("远端改动")]), actor: "agent")
        try apply(AgentRequest(command: "task.update", id: id, fields: [
            "notes": .string(local.0), "richNotes": .string(local.1), "expectedBodyHead": .string(editingBase)
        ]), actor: "mac")
        let result = projection.records[id]!
        precondition(result.notes == local.0 && result.bodyConflicts.map(\.notes) == ["远端改动"])
        print("PASS focused refresh, inline selection, emoji, pending native emission, marked text and conflict preservation")
    }
}

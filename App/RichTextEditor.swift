import SwiftUI
#if os(macOS)
import AppKit
private typealias EditorFont = NSFont
private typealias EditorImage = NSImage
#else
import UIKit
private typealias EditorFont = UIFont
private typealias EditorImage = UIImage
#endif

struct RichAction: Equatable { var id = UUID(); var name: String; var argument = "" }

@MainActor final class RichEditorController {
    var finishEditing: (() -> Void)?
    var insertImages: (([Data]) -> Void)?
    /// Returns false while native input has not reached the SwiftUI binding.
    var acceptBody: ((String, String) -> Bool)?
}

struct RichTextEditor: View {
    @Binding var text: String
    @Binding var rich: String
    var fillsSpace = false
    var isExpanded = false
    var controller: RichEditorController? = nil
    var toggleFocus: (() -> Void)? = nil
    var settled: () -> Void = {}
    @State private var action: RichAction?
    @State private var imageError: String?
    @State private var imageID: PhotoID?
    private struct PhotoID: Identifiable { let id: String }
    @State private var localController = RichEditorController()
    @State private var linkPrompt = false
    @State private var link = "https://"
    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    InlinePicturePicker(insert: { data in (controller ?? localController).insertImages?(data) }, failure: { imageError = $0 })
                    Divider().frame(height: 16)
                    tool("粗体", "bold", "bold"); tool("斜体", "italic", "italic"); tool("下划线", "underline", "underline"); tool("删除线", "strikethrough", "strike")
                    Menu { Button("大标题") { action = RichAction(name: "h1") }; Button("小标题") { action = RichAction(name: "h2") }; Button("正文") { action = RichAction(name: "body") }; Button("等宽文字") { action = RichAction(name: "code") } } label: { Image(systemName: "textformat.size").iconTarget() }.accessibilityLabel("文字样式")
                    tool("项目列表", "list.bullet", "bullet"); tool("编号列表", "list.number", "number")
                    Button { linkPrompt = true } label: { Image(systemName: "link") }.accessibilityLabel("插入链接")
                }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.vertical, 6)
            }
            Divider()
            NativeRichEditor(text: $text, rich: $rich, action: action, controller: controller ?? localController,
                             showImage: { imageID = PhotoID(id: $0) }, failure: { imageError = $0 }, settled: settled)
                .frame(minHeight: fillsSpace ? 0 : 210, maxHeight: fillsSpace ? .infinity : nil)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("描述").foregroundStyle(.tertiary).padding(.top, 10).padding(.leading, 12)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            if let toggleFocus {
                HStack {
                    Spacer()
                    Button {
                        (controller ?? localController).finishEditing?()
                        toggleFocus()
                    } label: {
                        Image(systemName: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    }.buttonStyle(.ink)
                        .accessibilityLabel(isExpanded ? "退出备注全屏" : "全屏查看备注")
                        .accessibilityIdentifier(isExpanded ? "exitNotesFullscreen" : "expandNotesFullscreen")
                        .help(isExpanded ? "退出备注全屏" : "全屏查看备注")
                }.padding(.horizontal, 8).padding(.bottom, 4)
            }
        }
            .sheet(item: $imageID) { photo in InlinePhotoView(id: photo.id) }
            .alert("插入图片失败", isPresented: Binding(get: { imageError != nil }, set: { if !$0 { imageError = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(imageError ?? "") }
            .alert("插入链接", isPresented: $linkPrompt) { TextField("https:// 或 \(AppConfiguration.urlScheme)://", text: $link); Button("取消", role: .cancel) {}; Button("插入") { if let url = URL(string: link), ["https", "http", AppConfiguration.urlScheme].contains(url.scheme ?? "") { action = RichAction(name: "link", argument: link) } } } message: { Text("选中文字时应用链接，未选中文字时直接插入网址。") }
    }
    private func tool(_ label: String, _ icon: String, _ command: String) -> some View { Button { action = RichAction(name: command) } label: { Image(systemName: icon) }.accessibilityLabel(label).help(label) }
}

@MainActor enum RichDocument {
    static let attachmentID = NSAttributedString.Key("LifeOSImageID")
    #if os(macOS)
    static let labelColor = NSColor.labelColor
    static let linkColor = NSColor.linkColor
    #else
    static let labelColor = UIColor.label
    static let linkColor = UIColor.link
    #endif

    // RTF stores static RGB and unstyled ranges otherwise default to black.
    // Apply dynamic colors to the display copy only, leaving rich content intact.
    private static func useSystemColors(_ value: NSMutableAttributedString) {
        guard value.length > 0 else { return }
        let range = NSRange(location: 0, length: value.length)
        value.addAttribute(.foregroundColor, value: labelColor, range: range)
        value.enumerateAttribute(.link, in: range) { url, span, _ in
            if url != nil { value.addAttribute(.foregroundColor, value: linkColor, range: span) }
        }
    }

    static func read(_ rich: String, plain: String) -> NSAttributedString {
        let value: NSMutableAttributedString
        if !rich.isEmpty, let data = Data(base64Encoded: rich),
           let formatted = try? NSMutableAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil),
           formatted.string == plain {
            value = formatted
        } else {
            value = NSMutableAttributedString(string: plain, attributes: [.font: EditorFont.preferredFont(forTextStyle: .body)])
        }
        useSystemColors(value)
        InlineImages.shared.sync(plain)
        for match in InlineImages.markerPattern.matches(in: plain, range: NSRange(location: 0, length: plain.utf16.count)).reversed() {
            let token = (plain as NSString).substring(with: match.range(at: 1))
            guard let id = UUID(uuidString: token)?.uuidString else { continue }
            value.replaceCharacters(in: match.range, with: attachment(id))
        }
        return value
    }

    #if os(macOS)
    typealias TextView = NSTextView
    #else
    typealias TextView = UITextView
    #endif

    /// Apply remote edits synchronously, including to a focused but clean editor.
    /// Inputs not yet represented by the binding must keep their old version head.
    static func receive(_ plain: String, rich: String, in editor: TextView, pending: Bool) -> Bool {
        guard !pending else { return false }
        #if os(macOS)
        guard !editor.hasMarkedText(), let storage = editor.textStorage else { return false }
        let selection = editor.selectedRange()
        #else
        guard editor.markedTextRange == nil else { return false }
        let storage = editor.textStorage
        let selection = editor.selectedRange
        #endif
        let value = read(rich, plain: plain)
        guard !storage.isEqual(to: value) else { return true }
        let adjusted = preservedSelection(selection, from: storage.string, to: value.string)
        storage.setAttributedString(value)
        #if os(macOS)
        editor.setSelectedRange(adjusted)
        #else
        editor.selectedRange = adjusted
        #endif
        return true
    }

    /// Keep a selection anchored to unchanged text on either side of an edit.
    /// Map the *rendered* strings so an inline photo occupies just one position.
    static func preservedSelection(_ range: NSRange, from old: String, to new: String) -> NSRange {
        let before = old.utf16.count, after = new.utf16.count
        guard range.location != NSNotFound, range.location <= before, range.length <= before - range.location else {
            return NSRange(location: after, length: 0)
        }
        var prefix = 0, suffix = 0
        for (a, b) in zip(old, new) {
            guard a == b && a.utf16.count == b.utf16.count else { break }
            prefix += a.utf16.count
        }
        for (a, b) in zip(old.reversed(), new.reversed()) {
            guard prefix + suffix + a.utf16.count <= min(before, after),
                  a == b && a.utf16.count == b.utf16.count else { break }
            suffix += a.utf16.count
        }
        func mapped(_ index: Int, isEnd: Bool) -> Int {
            if index < prefix || (index == prefix && (isEnd || index == before)) { return index }
            if index >= before - suffix { return after - (before - index) }
            return isEnd ? after - suffix : prefix
        }
        let start = mapped(range.location, isEnd: false)
        let end = range.length == 0 ? start : mapped(NSMaxRange(range), isEnd: true)
        return NSRange(location: start, length: max(0, end - start))
    }

    static func attachment(_ id: String) -> NSAttributedString {
        let file = NSTextAttachment()
        let thumb = InlineImages.shared.preview(id).flatMap { EditorImage(data: $0) }
        #if os(macOS)
        let image = thumb ?? NSImage(systemSymbolName: "photo", accessibilityDescription: "打开原图")
        #else
        let image = thumb ?? UIImage(systemName: "photo")
        #endif
        if let image {
            let scale = min(min(226 / max(1, image.size.width), 158 / max(1, image.size.height)), 1)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            #if os(macOS)
            image.size = size
            file.attachmentCell = NSTextAttachmentCell(imageCell: image)
            #else
            file.image = image
            #endif
            file.bounds = CGRect(origin: .zero, size: size)
        }
        let value = NSMutableAttributedString(attachment: file)
        value.addAttribute(attachmentID, value: id, range: NSRange(location: 0, length: 1))
        return value
    }

    static func serialized(_ value: NSAttributedString) -> (String, String) {
        let copy = NSMutableAttributedString(attributedString: value)
        // Replace attachments individually, even when a photo was copied twice.
        value.enumerateAttribute(.attachment, in: NSRange(location: 0, length: value.length), options: .reverse) { object, range, _ in
            guard object != nil else { return }
            for i in (range.location..<NSMaxRange(range)).reversed() {
                guard let id = value.attribute(attachmentID, at: i, effectiveRange: nil) as? String else { continue }
                let marker = NSAttributedString(string: "![图片](lifeos-image://\(id))", attributes: [.font: EditorFont.preferredFont(forTextStyle: .body)])
                copy.replaceCharacters(in: NSRange(location: i, length: 1), with: marker)
            }
        }
        if copy.length == 0 { return ("", "") }
        copy.removeAttribute(.foregroundColor, range: NSRange(location: 0, length: copy.length))
        let data = try? copy.data(from: NSRange(location: 0, length: copy.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        return (copy.string, data?.base64EncodedString() ?? "")
    }

    static func insert(_ images: [Data], into text: NSMutableAttributedString, at selection: NSRange) throws -> NSRange {
        guard !images.isEmpty else { return selection }
        let body = try images.map { try InlineImages.shared.importImage($0) }.joined(separator: "\n")
        let added = NSMutableAttributedString(attributedString: read("", plain: body))
        added.append(NSAttributedString(string: "\n", attributes: [.font: EditorFont.preferredFont(forTextStyle: .body), .foregroundColor: labelColor]))
        let location = min(selection.location, text.length)
        text.replaceCharacters(in: NSRange(location: location, length: min(selection.length, text.length - location)), with: added)
        return NSRange(location: location + added.length, length: 0)
    }

    static func refresh(_ id: String, in text: NSMutableAttributedString) {
        var positions: [Int] = []
        text.enumerateAttribute(attachmentID, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value as? String == id { positions.append(contentsOf: range.location..<NSMaxRange(range)) }
        }
        for position in positions where text.attribute(.attachment, at: position, effectiveRange: nil) != nil {
            text.replaceCharacters(in: NSRange(location: position, length: 1), with: attachment(id))
        }
    }

    // Apply shorthand only at the insertion cursor, outside the IME composition.
    static func markdown(in storage: NSMutableAttributedString, at selection: NSRange) -> NSRange? {
        guard selection.length == 0, selection.location > 1, selection.location <= storage.length else { return nil }
        let text = storage.string as NSString
        let start = text.paragraphRange(for: NSRange(location: selection.location, length: 0)).location
        let range = NSRange(location: start, length: selection.location - start)
        let line = text.substring(with: range)
        if ["- ", "* "].contains(line) {
            storage.replaceCharacters(in: range, with: "• ")
            return selection
        }
        for (prefix, style) in [("## ", "h2"), ("# ", "h1")] where line.hasPrefix(prefix) && line.utf16.count > prefix.utf16.count {
            storage.deleteCharacters(in: NSRange(location: start, length: prefix.utf16.count))
            let cursor = NSRange(location: selection.location - prefix.utf16.count, length: 0)
            return apply(RichAction(name: style), to: storage, selection: cursor)
        }
        for (delim, style) in [("**", "bold"), ("~~", "strike"), ("*", "italic")] where line.hasSuffix(delim) {
            let length = delim.utf16.count
            guard range.length > 2 * length, !(length == 1 && line.hasSuffix("**")) else { continue }
            let search = NSRange(location: start, length: range.length - length)
            let marker = text.range(of: delim, options: .backwards, range: search)
            guard marker.location != NSNotFound, marker.location + 2 * length < selection.location else { continue }
            if length == 1 && marker.location > start && text.character(at: marker.location - 1) == 42 { continue }
            let span = NSRange(location: marker.location, length: selection.location - marker.location - 2 * length)
            storage.deleteCharacters(in: NSRange(location: selection.location - length, length: length))
            storage.deleteCharacters(in: marker)
            _ = apply(RichAction(name: style), to: storage, selection: span)
            return NSRange(location: NSMaxRange(span), length: 0)
        }
        return nil
    }

    static func typingAttributes(_ action: RichAction, current: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        let sample = NSMutableAttributedString(string: "x", attributes: current)
        _ = apply(action, to: sample, selection: NSRange(location: 0, length: 1))
        return sample.attributes(at: 0, effectiveRange: nil)
    }
    static func apply(_ action: RichAction, to text: NSMutableAttributedString, selection: NSRange) -> NSRange {
        let range = NSRange(location: min(selection.location, text.length), length: min(selection.length, max(0, text.length - selection.location)))
        if ["bullet", "number", "checklist"].contains(action.name) {
            let paragraph = (text.string as NSString).paragraphRange(for: range)
            let raw = (text.string as NSString).substring(with: paragraph)
            let lines = raw.components(separatedBy: "\n")
            var positions: [(Int, String)] = []; var cursor = paragraph.location
            for (index, line) in lines.enumerated() {
                if index < lines.count - 1 || !line.isEmpty || lines.count == 1 {
                    let prefix = action.name == "bullet" ? "• " : action.name == "number" ? "\(index + 1). " : "☐ "
                    positions.append((cursor, prefix))
                }
                cursor += (line as NSString).length + 1
            }
            for (position, prefix) in positions.reversed() { text.insert(NSAttributedString(string: prefix, attributes: [.font: EditorFont.systemFont(ofSize: 15), .foregroundColor: labelColor]), at: position) }
            return NSRange(location: range.location + (positions.first?.1.utf16.count ?? 0), length: 0)
        }
        if action.name == "link" {
            if range.length == 0 { text.insert(NSAttributedString(string: action.argument, attributes: [.link: action.argument, .font: EditorFont.systemFont(ofSize: 15), .foregroundColor: linkColor]), at: range.location); return NSRange(location: range.location + action.argument.utf16.count, length: 0) }
            text.addAttributes([.link: action.argument, .foregroundColor: linkColor], range: range)
            return range
        }
        let target = ["h1", "h2", "body"].contains(action.name) ? (text.string as NSString).paragraphRange(for: range) : range
        guard target.length > 0 else { return range }
        if action.name == "underline" || action.name == "strike" {
            let key: NSAttributedString.Key = action.name == "underline" ? .underlineStyle : .strikethroughStyle
            let enabled = (text.attribute(key, at: target.location, effectiveRange: nil) as? Int ?? 0) != 0
            text.addAttribute(key, value: enabled ? 0 : NSUnderlineStyle.single.rawValue, range: target); return range
        }
        text.enumerateAttribute(.font, in: target) { value, segment, _ in
            let font = value as? EditorFont ?? EditorFont.systemFont(ofSize: 15)
            var next = font
            switch action.name {
            case "h1": next = EditorFont.boldSystemFont(ofSize: 25)
            case "h2": next = EditorFont.boldSystemFont(ofSize: 20)
            case "body": next = EditorFont.systemFont(ofSize: 15)
            case "code": next = EditorFont.monospacedSystemFont(ofSize: 14, weight: .regular)
            case "bold", "italic":
                #if os(macOS)
                let trait: NSFontTraitMask = action.name == "bold" ? .boldFontMask : .italicFontMask
                next = NSFontManager.shared.traits(of: font).contains(trait) ? NSFontManager.shared.convert(font, toNotHaveTrait: trait) : NSFontManager.shared.convert(font, toHaveTrait: trait)
                #else
                let trait: UIFontDescriptor.SymbolicTraits = action.name == "bold" ? .traitBold : .traitItalic
                var traits = font.fontDescriptor.symbolicTraits
                if traits.contains(trait) { traits.remove(trait) } else { traits.insert(trait) }
                if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) { next = UIFont(descriptor: descriptor, size: font.pointSize) }
                #endif
            default: break
            }
            text.addAttribute(.font, value: next, range: segment)
        }
        return range
    }
}

#if os(macOS)
private final class PictureTextView: NSTextView {
    var insertImages: (([Data]) -> Void)?
    var showImage: ((String) -> Void)?
    var failure: ((String) -> Void)?
    var refresh: NSObjectProtocol?
    deinit { if let refresh { NotificationCenter.default.removeObserver(refresh) } }
    override func paste(_ sender: Any?) {
        if !readImages(.general) { super.paste(sender) }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: [.fileURL, .png, .tiff]) != nil { return .copy }
        return super.draggingEntered(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        setSelectedRange(NSRange(location: min(index, string.utf16.count), length: 0))
        return readImages(sender.draggingPasteboard) || super.performDragOperation(sender)
    }
    private func readImages(_ pasteboard: NSPasteboard) -> Bool {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            do { insertImages?(try urls.map { try Data(contentsOf: $0, options: .mappedIfSafe) }) }
            catch { failure?(error.localizedDescription) }
            return true
        }
        let images = (pasteboard.pasteboardItems ?? []).compactMap { $0.data(forType: .png) ?? $0.data(forType: .tiff) }
        if !images.isEmpty { insertImages?(images); return true }
        return false
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let layoutManager, let textContainer, let textStorage {
            let hit = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
            let glyph = layoutManager.glyphIndex(for: hit, in: textContainer)
            if glyph < layoutManager.numberOfGlyphs,
               layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(hit),
               let id = textStorage.attribute(RichDocument.attachmentID, at: layoutManager.characterIndexForGlyph(at: glyph), effectiveRange: nil) as? String {
                showImage?(id)
                return
            }
        }
        super.mouseDown(with: event)
    }
}
private struct NativeRichEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var rich: String
    let action: RichAction?
    let controller: RichEditorController
    let showImage: (String) -> Void
    let failure: (String) -> Void
    let settled: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        let editor = PictureTextView(); editor.isRichText = true; editor.allowsUndo = true; editor.importsGraphics = false; editor.drawsBackground = false
        editor.isAutomaticDataDetectionEnabled = false; editor.isAutomaticLinkDetectionEnabled = false; editor.isAutomaticTextCompletionEnabled = false
        editor.minSize = .zero; editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false; editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true; editor.textContainerInset = NSSize(width: 8, height: 10)
        editor.textStorage?.setAttributedString(RichDocument.read(rich, plain: text)); editor.delegate = context.coordinator
        editor.registerForDraggedTypes(editor.registeredDraggedTypes + [.fileURL, .png, .tiff])
        editor.showImage = showImage
        editor.failure = failure
        editor.refresh = NotificationCenter.default.addObserver(forName: InlineImages.previewReady, object: nil, queue: .main) { [weak editor] note in
            guard let id = note.object as? String else { return }
            Task { @MainActor in if let storage = editor?.textStorage { RichDocument.refresh(id, in: storage) } }
        }
        controller.insertImages = { [weak editor, weak coordinator = context.coordinator] images in
            guard let editor, let storage = editor.textStorage else { return }
            do {
                let range = try RichDocument.insert(images, into: storage, at: editor.selectedRange())
                editor.setSelectedRange(range)
                editor.scrollRangeToVisible(range)
                coordinator?.emit(editor, immediately: true)
            } catch { coordinator?.parent.failure(error.localizedDescription) }
        }
        editor.insertImages = controller.insertImages
        controller.acceptBody = { [weak editor, weak coordinator = context.coordinator] plain, formatted in
            guard let editor, let coordinator else { return true }
            return coordinator.receive(plain, rich: formatted, in: editor)
        }
        controller.finishEditing = { [weak editor, weak coordinator = context.coordinator] in
            guard let editor else { return }
            editor.unmarkText()
            if editor.window?.firstResponder === editor { editor.window?.makeFirstResponder(nil) }
            coordinator?.flush(editor)
        }
        editor.typingAttributes[.foregroundColor] = NSColor.labelColor
        editor.insertionPointColor = .controlAccentColor
        editor.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue]
        scroll.documentView = editor; return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? NSTextView else { return }
        if let action, context.coordinator.actionID != action.id {
            context.coordinator.actionID = action.id
            if editor.selectedRange().length == 0 && ["bold", "italic", "underline", "strike", "code"].contains(action.name) {
                editor.typingAttributes = RichDocument.typingAttributes(action, current: editor.typingAttributes)
                editor.window?.makeFirstResponder(editor); return
            }
            let value = NSMutableAttributedString(attributedString: editor.attributedString())
            let range = RichDocument.apply(action, to: value, selection: editor.selectedRange())
            editor.textStorage?.setAttributedString(value); editor.setSelectedRange(range)
            context.coordinator.emit(editor); editor.window?.makeFirstResponder(editor)
        } else {
            _ = context.coordinator.receive(text, rich: rich, in: editor)
        }
    }
    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NativeRichEditor; var actionID: UUID?
        var lastText: String; var lastRich: String
        private var emission = 0
        private var pendingEmission = false
        init(_ parent: NativeRichEditor) { self.parent = parent; lastText = parent.text; lastRich = parent.rich }
        func receive(_ text: String, rich: String, in editor: RichDocument.TextView) -> Bool {
            if text == lastText && rich == lastRich { return true }
            guard RichDocument.receive(text, rich: rich, in: editor, pending: pendingEmission) else { return false }
            lastText = text
            lastRich = rich
            return true
        }
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView, !editor.hasMarkedText() else { return }
            if let storage = editor.textStorage, let cursor = RichDocument.markdown(in: storage, at: editor.selectedRange()) {
                editor.setSelectedRange(cursor)
            }
            emit(editor)
        }
        func textDidEndEditing(_ notification: Notification) {
            DispatchQueue.main.async { [weak self] in self?.parent.settled() }
        }
        func flush(_ editor: NSTextView) {
            if pendingEmission || RichDocument.serialized(editor.attributedString()).0 != lastText { emit(editor, immediately: true) }
        }
        func emit(_ editor: NSTextView, immediately: Bool = false) {
            let (plain, rich) = RichDocument.serialized(editor.attributedString())
            lastText = plain; lastRich = rich; emission += 1; pendingEmission = true; let version = emission
            let publish: @MainActor @Sendable () -> Void = { [weak self] in
                guard let self, self.emission == version else { return }
                self.pendingEmission = false
                self.parent.text = plain; self.parent.rich = rich
                self.parent.settled()
            }
            if immediately { publish() } else { DispatchQueue.main.async(execute: publish) }
        }
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)), let id = TaskLink.id(from: url) { NotificationCenter.default.post(name: .daylineOpenTask, object: id); return true }
            return false
        }
    }
}
#else
private final class PictureTextView: UITextView, UIGestureRecognizerDelegate {
    var showImage: ((String) -> Void)?
    var insertImages: (([Data]) -> Void)?
    override func paste(_ sender: Any?) {
        if let images = UIPasteboard.general.images, !images.isEmpty {
            insertImages?(images.compactMap { $0.pngData() })
        } else { super.paste(sender) }
    }
    var refresh: NSObjectProtocol?
    deinit { if let refresh { NotificationCenter.default.removeObserver(refresh) } }
    @objc func showPhoto(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        let hit = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let glyph = layoutManager.glyphIndex(for: hit, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs,
              layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(hit),
              let id = textStorage.attribute(RichDocument.attachmentID, at: layoutManager.characterIndexForGlyph(at: glyph), effectiveRange: nil) as? String else { return }
        showImage?(id)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
}
private struct NativeRichEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var rich: String
    let action: RichAction?
    let controller: RichEditorController
    let showImage: (String) -> Void
    let failure: (String) -> Void
    let settled: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let editor = PictureTextView(); editor.backgroundColor = .clear; editor.isScrollEnabled = true; editor.allowsEditingTextAttributes = true
        editor.dataDetectorTypes = []; editor.attributedText = RichDocument.read(rich, plain: text); editor.delegate = context.coordinator
        editor.showImage = showImage
        let tap = UITapGestureRecognizer(target: editor, action: #selector(PictureTextView.showPhoto(_:)))
        tap.delegate = editor
        tap.cancelsTouchesInView = false
        editor.addGestureRecognizer(tap)
        editor.refresh = NotificationCenter.default.addObserver(forName: InlineImages.previewReady, object: nil, queue: .main) { [weak editor] note in
            guard let id = note.object as? String else { return }
            Task { @MainActor in if let storage = editor?.textStorage { RichDocument.refresh(id, in: storage) } }
        }
        controller.insertImages = { [weak editor, weak coordinator = context.coordinator] images in
            guard let editor else { return }
            do {
                let range = try RichDocument.insert(images, into: editor.textStorage, at: editor.selectedRange)
                editor.selectedRange = range
                editor.scrollRangeToVisible(range)
                coordinator?.emit(editor, immediately: true)
            } catch { coordinator?.parent.failure(error.localizedDescription) }
        }
        editor.insertImages = controller.insertImages
        controller.acceptBody = { [weak editor, weak coordinator = context.coordinator] plain, formatted in
            guard let editor, let coordinator else { return true }
            return coordinator.receive(plain, rich: formatted, in: editor)
        }
        controller.finishEditing = { [weak editor, weak coordinator = context.coordinator] in
            guard let editor else { return }
            editor.unmarkText()
            editor.resignFirstResponder()
            coordinator?.flush(editor)
        }
        editor.adjustsFontForContentSizeCategory = true; editor.tintColor = .systemBlue
        editor.typingAttributes[.foregroundColor] = UIColor.label
        editor.linkTextAttributes = [.foregroundColor: UIColor.link, .underlineStyle: NSUnderlineStyle.single.rawValue]
        editor.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8); return editor
    }
    func updateUIView(_ editor: UITextView, context: Context) {
        context.coordinator.parent = self
        if let action, context.coordinator.actionID != action.id {
            context.coordinator.actionID = action.id
            if editor.selectedRange.length == 0 && ["bold", "italic", "underline", "strike", "code"].contains(action.name) {
                editor.typingAttributes = RichDocument.typingAttributes(action, current: editor.typingAttributes)
                editor.becomeFirstResponder(); return
            }
            let value = NSMutableAttributedString(attributedString: editor.attributedText ?? NSAttributedString(string: ""))
            let range = RichDocument.apply(action, to: value, selection: editor.selectedRange)
            editor.attributedText = value; editor.selectedRange = range; context.coordinator.emit(editor); editor.becomeFirstResponder()
        } else {
            _ = context.coordinator.receive(text, rich: rich, in: editor)
        }
    }
    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NativeRichEditor; var actionID: UUID?
        var lastText: String; var lastRich: String
        private var emission = 0
        private var pendingEmission = false
        init(_ parent: NativeRichEditor) { self.parent = parent; lastText = parent.text; lastRich = parent.rich }
        func receive(_ text: String, rich: String, in editor: RichDocument.TextView) -> Bool {
            if text == lastText && rich == lastRich { return true }
            guard RichDocument.receive(text, rich: rich, in: editor, pending: pendingEmission) else { return false }
            lastText = text
            lastRich = rich
            return true
        }
        func textViewDidChange(_ editor: UITextView) {
            guard editor.markedTextRange == nil else { return }
            if let cursor = RichDocument.markdown(in: editor.textStorage, at: editor.selectedRange) { editor.selectedRange = cursor }
            emit(editor)
        }
        func textViewDidEndEditing(_ editor: UITextView) {
            DispatchQueue.main.async { [weak self] in self?.parent.settled() }
        }
        func flush(_ editor: UITextView) {
            if pendingEmission || RichDocument.serialized(editor.textStorage).0 != lastText { emit(editor, immediately: true) }
        }
        func emit(_ editor: UITextView, immediately: Bool = false) {
            let (plain, rich) = RichDocument.serialized(editor.textStorage)
            lastText = plain; lastRich = rich; emission += 1; pendingEmission = true; let version = emission
            let publish: @MainActor @Sendable () -> Void = { [weak self] in
                guard let self, self.emission == version else { return }
                self.pendingEmission = false
                self.parent.text = plain; self.parent.rich = rich
                self.parent.settled()
            }
            if immediately { publish() } else { DispatchQueue.main.async(execute: publish) }
        }
        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = textItem.content, let id = TaskLink.id(from: url) else { return defaultAction }
            return UIAction { _ in NotificationCenter.default.post(name: .daylineOpenTask, object: id) }
        }
    }
}
#endif

struct FocusedNotesView: View {
    let title: String
    @Binding var text: String
    @Binding var rich: String
    let controller: RichEditorController
    let close: () -> Void
    let settled: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                Text(title).font(.headline).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                Button("完成", action: close).buttonStyle(.ink).keyboardShortcut(.cancelAction)
                    .accessibilityLabel("结束全屏查看备注")
            }.padding(.horizontal, 20).padding(.vertical, 10)
            RichTextEditor(text: $text, rich: $rich, fillsSpace: true, isExpanded: true, controller: controller, toggleFocus: close, settled: settled)
                .frame(maxWidth: 1100, maxHeight: .infinity).padding(.horizontal, 12)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).paperSurface().daylineTheme()
    }
}

#if os(macOS)
/// A separate native full-screen window keeps the task workspace and its scroll position intact.
struct NotesFocusWindow: NSViewRepresentable {
    @Binding var isPresented: Bool
    let content: AnyView
    let close: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }
    func updateNSView(_ anchor: NSView, context: Context) {
        context.coordinator.update(presented: isPresented, content: content, close: close, screen: anchor.window?.screen)
    }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.dispose() }

    final class Coordinator: NSObject, NSWindowDelegate {
        private var window: NSWindow?
        private var host: NSHostingView<AnyView>?
        private var close: (() -> Void)?
        private var wantsPresented = false
        private var leavingFullscreen = false
        func update(presented: Bool, content: AnyView, close: @escaping () -> Void, screen: NSScreen?) {
            self.close = close; wantsPresented = presented
            if !presented { requestClose(); return }
            if let host { host.rootView = content; return }
            let frame = (screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1100, height: 800)
            let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "备注 · Life · OS"; window.isReleasedWhenClosed = false
            window.collectionBehavior = [.fullScreenPrimary]; window.minSize = NSSize(width: 500, height: 400)
            window.delegate = self
            let host = NSHostingView(rootView: content); window.contentView = host
            self.window = window; self.host = host
            window.makeKeyAndOrderFront(nil)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, self.wantsPresented else { return }
                window.toggleFullScreen(nil)
            }
        }
        private func requestClose() {
            guard let window else { return }
            if window.styleMask.contains(.fullScreen) {
                if !leavingFullscreen { leavingFullscreen = true; window.toggleFullScreen(nil) }
            } else { window.close() }
        }
        func windowShouldClose(_ sender: NSWindow) -> Bool { close?(); return true }
        func windowDidExitFullScreen(_ notification: Notification) { close?(); window?.close() }
        func windowWillClose(_ notification: Notification) {
            close?(); window = nil; host = nil; leavingFullscreen = false
        }
        func dispose() { close?(); window?.delegate = nil; window?.close(); window = nil; host = nil }
    }
}
#endif

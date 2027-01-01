import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

@MainActor private final class MacShareDraft: ObservableObject {
    @Published var title = ""
    @Published var targets: [MacImageTarget] = []
    @Published var target: String?
    @Published var previews: [NSImage] = []
    @Published var loading = true
    @Published var error: String?
    var ids: [String] = []
    var selected: MacImageTarget? { targets.first { $0.id == target } }
    var valid: Bool {
        !loading && !ids.isEmpty && (selected != nil || !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

final class MacShareViewController: NSViewController {
    private let draft = MacShareDraft()
    private var loading: Task<Void, Never>?
    private var committed = false

    override func loadView() {
        let content = MacShareSheet(draft: draft, save: { [weak self] in self?.save() },
                                    cancel: { [weak self] in self?.cancel() })
        let hosting = NSHostingView(rootView: content)
        preferredContentSize = NSSize(width: 432, height: 274)
        hosting.frame = NSRect(origin: .zero, size: preferredContentSize)
        view = hosting
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard loading == nil else { return }
        loading = Task { await loadImages() }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        // The host may dismiss the extension without pressing Cancel.
        loading?.cancel()
        discard()
    }

    private func loadImages() async {
        defer { draft.loading = false }
        #if DAYLINE_LOCAL
        draft.error = "请使用已配置 App Group 的签名版本分享图片。"
        #else
        do {
            let folder = try SharedInbox.directory()
            draft.targets = (try? MacImageTarget.read(in: folder)) ?? []
            let inputs = extensionContext?.inputItems as? [NSExtensionItem] ?? []
            let providers = inputs.flatMap { $0.attachments ?? [] }
            guard Self.accepts(providers) else { throw CommandError("image_only", "请选择 1 至 100 张图片。") }
            for provider in providers {
                try Task.checkCancellation()
                let id = UUID().uuidString
                let destination = folder.appendingPathComponent(id + ".image")
                let thumbnail = try await Self.load(provider, into: destination)
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: destination)
                    return
                }
                draft.ids.append(id)
                draft.previews.append(NSImage(cgImage: thumbnail, size: .zero))
            }
        } catch {
            discard()
            draft.error = error.localizedDescription
        }
        #endif
    }

    static func accepts(_ providers: [NSItemProvider]) -> Bool {
        (1...100).contains(providers.count) && providers.allSatisfy {
            $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }
    }

    // NSItemProvider may remove the original when the callback returns. Preserve
    // the original bytes and retain only a small thumbnail in the extension.
    static func load(_ provider: NSItemProvider, into destination: URL) async throws -> CGImage {
        let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
            ?? UTType.image.identifier
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                do {
                    if let error { throw error }
                    let options: [CFString: Any] = [
                        kCGImageSourceThumbnailMaxPixelSize: 180,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceCreateThumbnailFromImageAlways: true
                    ]
                    guard let url, url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let detected = CGImageSourceGetType(source), UTType(detected as String)?.conforms(to: .image) == true,
                          let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                        throw CommandError("invalid_image", "无法读取所选图片。")
                    }
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume(returning: preview)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func save() {
        guard !committed, draft.valid else { return }
        do {
            let source = SharedCapture(title: draft.selected?.title ?? draft.title,
                                       notes: "images:" + draft.ids.joined(separator: ","), targetID: draft.target)
            try SharedInbox.save(source)
            committed = true
            extensionContext?.completeRequest(returningItems: nil)
        } catch { draft.error = error.localizedDescription }
    }

    private func discard() {
        guard !committed, !draft.ids.isEmpty, let folder = try? SharedInbox.directory() else { return }
        for id in draft.ids {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(id + ".image"))
        }
        draft.ids.removeAll()
        draft.previews.removeAll()
    }

    private func cancel() {
        loading?.cancel()
        discard()
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }
}

private struct MacShareSheet: View {
    @ObservedObject var draft: MacShareDraft
    let save: () -> Void
    let cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("存入 Life · OS").font(.headline)
                Spacer()
                if draft.loading { ProgressView().controlSize(.small) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(draft.previews.indices, id: \.self) { index in
                        Image(nsImage: draft.previews[index]).resizable().scaledToFill()
                            .frame(width: 62, height: 62).clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
            }.frame(height: 62)
            Picker("保存至", selection: $draft.target) {
                Text("收集箱新任务").tag(nil as String?)
                if !draft.targets.isEmpty { Divider() }
                ForEach(draft.targets) { record in
                    Text(record.title + " · " + record.list).tag(Optional(record.id))
                }
            }
            if draft.target == nil {
                TextField("任务标题", text: $draft.title).textFieldStyle(.roundedBorder)
            } else {
                Text("图片将追加到正文末尾。如果任务已移除，将另存为收集箱任务。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = draft.error { Text(error).font(.caption).foregroundStyle(.red) }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button("保存", action: save).keyboardShortcut(.defaultAction).disabled(!draft.valid)
            }
        }.padding(18).frame(width: 432, height: 274)
    }
}

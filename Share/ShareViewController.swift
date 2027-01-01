import UIKit
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

@MainActor final class ShareDraft: ObservableObject {
    @Published var title = ""
    @Published var targets: [PersonalWidgetSnapshot.Item] = []
    @Published var targetID: String?
    var target: PersonalWidgetSnapshot.Item? { targets.first { $0.id == targetID } }
    @Published var previews: [UIImage] = []
    @Published var loading = true
    @Published var error: String?
    var imageIDs: [String] = []
}

final class ShareViewController: UIViewController {
    private let draft = ShareDraft()
    private var loading: Task<Void, Never>?
    private var committed = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let child = UIHostingController(rootView: ShareCaptureView(
            draft: draft, save: { [weak self] in self?.save() }, cancel: { [weak self] in self?.cancel() }
        ))
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        child.didMove(toParent: self)
        loading = Task {
            defer { draft.loading = false }
            do {
                if let snapshot = try? PersonalWidgetFiles.shared().snapshot() {
                    draft.targets = snapshot.items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                }
                let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
                let providers = items.flatMap { $0.attachments ?? [] }.filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
                guard !providers.isEmpty else { throw CommandError("image_only", "请选择图片。") }
                let directory = try SharedInbox.directory()
                for provider in providers {
                    try Task.checkCancellation()
                    let id = UUID().uuidString
                    let url = directory.appendingPathComponent(id + ".image")
                    let preview = try await Self.copyImage(provider, to: url)
                    if Task.isCancelled {
                        try? FileManager.default.removeItem(at: url)
                        return
                    }
                    draft.imageIDs.append(id)
                    draft.previews.append(UIImage(cgImage: preview))
                }
            } catch {
                discard()
                draft.error = error.localizedDescription
            }
        }
    }

    // The source URL is temporary and only valid during the provider callback.
    // Keep only thumbnails in memory, even when sharing a collection of photos.
    private static func copyImage(_ provider: NSItemProvider, to target: URL) async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { source, error in
                do {
                    if let error { throw error }
                    let options: [CFString: Any] = [
                        kCGImageSourceThumbnailMaxPixelSize: 180,
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true
                    ]
                    guard let source, let input = CGImageSourceCreateWithURL(source as CFURL, nil),
                          let thumbnail = CGImageSourceCreateThumbnailAtIndex(input, 0, options as CFDictionary) else {
                        throw CommandError("unreadable_image", "无法读取所选图片。")
                    }
                    try FileManager.default.copyItem(at: source, to: target)
                    continuation.resume(returning: thumbnail)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func save() {
        guard !committed, !draft.imageIDs.isEmpty else { return }
        do {
            let notes = "images:" + draft.imageIDs.joined(separator: ",")
            try SharedInbox.save(SharedCapture(title: draft.target?.title ?? draft.title, notes: notes, targetID: draft.targetID))
            committed = true
            extensionContext?.completeRequest(returningItems: nil)
        } catch { draft.error = error.localizedDescription }
    }
    private func discard() {
        guard !committed, let dir = try? SharedInbox.directory() else { return }
        for id in draft.imageIDs { try? FileManager.default.removeItem(at: dir.appendingPathComponent(id + ".image")) }
        draft.imageIDs.removeAll()
        draft.previews.removeAll()
    }
    private func cancel() {
        loading?.cancel()
        discard()
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }
}

struct ShareCaptureView: View {
    @ObservedObject var draft: ShareDraft
    let save: () -> Void
    let cancel: () -> Void
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !draft.targets.isEmpty {
                        Picker("保存至", selection: $draft.targetID) {
                            Text("新建任务").tag(nil as String?)
                            ForEach(draft.targets) { task in Text(task.title).tag(Optional(task.id)) }
                        }.pickerStyle(.navigationLink)
                    }
                    if draft.targetID == nil { TextField("任务标题", text: $draft.title) }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(draft.previews.indices, id: \.self) { index in
                                Image(uiImage: draft.previews[index]).resizable().scaledToFill()
                                    .frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            if draft.loading { ProgressView() }
                        }
                    }
                } footer: {
                    Text(draft.targetID == nil
                         ? "下次打开 Life · OS 时，图片将插入收集箱新任务的正文。"
                         : "下次打开 Life · OS 时，图片将追加到任务末尾。如原任务已移除，图片将另存为收集箱任务。")
                }
                if let error = draft.error { Text(error).foregroundStyle(.red) }
            }.navigationTitle("存入 Life · OS").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消", action: cancel) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存", action: save)
                            .disabled(draft.loading || draft.previews.isEmpty || (draft.target == nil && draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    }
                }
        }
    }
}

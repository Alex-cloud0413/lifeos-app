import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
import UIKit
#else
import AppKit
#endif

struct InlinePicturePicker: View {
    let insert: ([Data]) -> Void
    let failure: (String) -> Void
    @State private var importer = false
    #if os(iOS)
    @State private var camera = false
    @State private var library = false
    @State private var choices: [PhotosPickerItem] = []
    #endif

    var body: some View {
        Group {
            #if os(iOS)
            Menu {
                Button { library = true } label: { Label("从相册选择", systemImage: "photo.on.rectangle") }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button { camera = true } label: { Label("拍照", systemImage: "camera") }
                }
                Button { importer = true } label: { Label("选取图片文件", systemImage: "folder") }
            } label: { Image(systemName: "photo").iconTarget() }
                .photosPicker(isPresented: $library, selection: $choices, selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current)
                .onChange(of: choices) { _, selected in
                    guard !selected.isEmpty else { return }
                    choices = []
                    Task {
                        do {
                            var images: [Data] = []
                            for item in selected {
                                guard let data = try await item.loadTransferable(type: Data.self) else {
                                    throw CommandError("missing_image", "无法读取所选照片。")
                                }
                                images.append(data)
                            }
                            insert(images)
                        } catch { failure(error.localizedDescription) }
                    }
                }
                .fullScreenCover(isPresented: $camera) {
                    InlineCamera { data in
                        camera = false
                        if let data { insert([data]) }
                    }.ignoresSafeArea()
                }
            #else
            Button { importer = true } label: { Image(systemName: "photo").iconTarget() }
            #endif
        }.help("插入图片").accessibilityLabel("插入图片")
            .fileImporter(isPresented: $importer, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                do {
                    let urls = try result.get()
                    insert(try urls.map { url in
                        let granted = url.startAccessingSecurityScopedResource()
                        defer { if granted { url.stopAccessingSecurityScopedResource() } }
                        return try Data(contentsOf: url, options: .mappedIfSafe)
                    })
                } catch { failure(error.localizedDescription) }
            }
    }
}

#if os(iOS)
private struct InlineCamera: UIViewControllerRepresentable {
    let finish: (Data?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ view: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let finish: (Data?) -> Void
        init(_ finish: @escaping (Data?) -> Void) { self.finish = finish }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let url = info[.imageURL] as? URL, let data = try? Data(contentsOf: url) { finish(data); return }
            finish((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 1))
        }
    }
}
#endif

struct InlinePhotoView: View {
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var image: Image?
    @State private var error: String?
    @State private var attempt = 0
    @State private var zoom = 1.0
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { zoom = max(1, zoom / 2) } label: { Image(systemName: "minus.magnifyingglass") }.disabled(zoom == 1)
                Button { zoom = min(8, zoom * 2) } label: { Image(systemName: "plus.magnifyingglass") }.disabled(zoom == 8)
                Spacer()
                if error == nil && image == nil { ProgressView().controlSize(.small) }
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            GeometryReader { geometry in
                if let image {
                    ScrollView([.horizontal, .vertical]) {
                        image.resizable().scaledToFit()
                            .frame(width: geometry.size.width * zoom, height: geometry.size.height * zoom)
                            .onTapGesture(count: 2) { zoom = zoom == 1 ? 2 : 1 }
                    }
                }
            }
            if let error {
                HStack {
                    Text(error).foregroundStyle(.secondary).font(.caption)
                    Spacer()
                    Button("重试") { attempt += 1 }
                }.padding()
            }
        }.task(id: attempt) {
            error = nil
            if let thumb = InlineImages.shared.preview(id) { image = platformImage(thumb) }
            do {
                let url = try await InlineImages.shared.original(id)
                guard let value = platformImage(try Data(contentsOf: url, options: .mappedIfSafe)) else {
                    throw CommandError("invalid_image", "无法打开原图。")
                }
                image = value
            } catch { self.error = "原图暂不可用。\(error.localizedDescription)" }
        }
        #if os(macOS)
        .frame(minWidth: 500, idealWidth: 760, minHeight: 420, idealHeight: 550)
        #endif
    }
    private func platformImage(_ data: Data) -> Image? {
        #if os(iOS)
        UIImage(data: data).map(Image.init(uiImage:))
        #else
        NSImage(data: data).map(Image.init(nsImage:))
        #endif
    }
}

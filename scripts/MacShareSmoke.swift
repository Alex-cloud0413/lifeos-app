import AppKit
import Foundation
import UniformTypeIdentifiers

@main struct MacShareSmoke {
    @MainActor static func main() async throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }
        let sampleURLs = ["mac-128@2x.png", "mac-16@1x.png"].map {
            URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset/" + $0)
        }
        let providers = sampleURLs.map { source in
            let provider = NSItemProvider()
            provider.registerFileRepresentation(for: .png, visibility: .all, openInPlace: false) { handler in
                handler(source, false, nil)
                return nil
            }
            return provider
        }
        precondition(MacShareViewController.accepts(providers))
        let text = NSItemProvider(object: NSString(string: "文本"))
        precondition(!MacShareViewController.accepts([text]))
        precondition(!MacShareViewController.accepts(providers + [text]))
        precondition(!MacShareViewController.accepts([]))
        for (index, provider) in providers.enumerated() {
            let destination = directory.appendingPathComponent(UUID().uuidString + ".image")
            let image = try await MacShareViewController.load(provider, into: destination)
            precondition(image.width > 0 && image.width <= 180)
            let expected = try Data(contentsOf: sampleURLs[index])
            let actual = try Data(contentsOf: destination)
            precondition(expected == actual)
        }
        let invalid = directory.appendingPathComponent("wrong.png")
        try Data("invalid image".utf8).write(to: invalid)
        let disguised = NSItemProvider()
        disguised.registerFileRepresentation(for: .png, visibility: .all, openInPlace: false) { callback in
            callback(invalid, false, nil)
            return nil
        }
        let destination = directory.appendingPathComponent("untrusted.image")
        do {
            _ = try await MacShareViewController.load(disguised, into: destination)
            fatalError("Accepted a non-image")
        } catch {
            precondition(!fileManager.fileExists(atPath: destination.path))
        }
        let changes = [
            Change(entity: "task:one", fields: ["title": .string("任务一"), "notes": .string("PrivateBody")]),
            Change(entity: "task:two", fields: ["title": .string("任务二"), "trashed": .flag(true)]),
            Change(entity: "task:three", fields: ["title": .string("任务三"), "completed": .flag(true)])
        ]
        let projection = Projection(events: [ChangeEvent(actor: "local", clock: 1, changes: changes)])
        try MacImageTarget.publish(MacImageTarget.available(in: projection), in: directory)
        let data = try Data(contentsOf: directory.appendingPathComponent("MacShare.targets"))
        precondition(!String(decoding: data, as: UTF8.self).contains("PrivateBody"))
        let entries = try MacImageTarget.read(in: directory)
        precondition(entries.map(\.id) == ["task:one"] && entries.first?.list == "收集箱")
        print("PASS  Mac 图片分享的类型限制、两张原图逐字节保留、缩略图、错误类型拒收与目标任务索引")
    }
}

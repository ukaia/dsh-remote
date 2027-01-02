import Foundation
import Testing
import UIKit
@testable import DSHRemote

private func png(width: Double = 2, height: Double = 2) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { $0.fill(CGRect(x: 0, y: 0, width: width, height: height)) }
}

@Suite("Images in an answer") struct MarkdownImageTests {
    /// Each block as its text, or the images it shows.
    private func outline(_ text: String) -> [String] {
        Markdown.parse(text).map { block in
            switch block.content {
            case .paragraph(let text): "text: " + String(text.characters)
            case .images(let images): "images: " + images.map { "\($0.name) = \($0.path)" }.joined(separator: ", ")
            case .list: "list"
            case .table: "table"
            default: "other"
            }
        }
    }

    @Test func standWhereTheyAreWritten() {
        #expect(outline("Before\n![The tile](/tmp/a.png)\nand after") == ["text: Before", "images: The tile = /tmp/a.png", "text: and after"])
        #expect(outline("**Bold** ![One](/1.png) ![Two](/2.png)") == ["text: Bold", "images: One = /1.png, Two = /2.png"])
        #expect(outline("No image, `![code](/a.png)`") == ["text: No image, ![code](/a.png)"])
    }

    @Test(arguments: [
        ("</Users/me/DSH App & Plug-in/a b.png>", "/Users/me/DSH App & Plug-in/a b.png"),
        ("docs/a%20b.png", "docs/a b.png"), ("~/a.png", "~/a.png"), ("/a#1.png", "/a#1.png"),
        (#"<C:\Users\me\a b.png>"#, #"C:\Users\me\a b.png"#),
        ("file:///Users/me/a%20b.png", "/Users/me/a b.png"), ("file:///C:/me/a.png", "C:/me/a.png"),
    ])
    func keepThePathOfTheComputer(written: String, path: String) {
        #expect(outline("![x](\(written))") == ["images: x = \(path)"])
    }

    @Test func areNamedByTheirFileWithoutACaption() {
        #expect(outline("![](/tmp/shot.png)") == ["images: shot.png = /tmp/shot.png"])
    }

    /// A list or table keeps the captions in place and shows the images below.
    @Test func followListsAndTables() {
        #expect(outline("- One ![a](/a.png)\n- ![b](/b.png)") == ["list", "images: a = /a.png, b = /b.png"])
        #expect(outline("| Before | After |\n|---|---|\n| ![a](/a.png) | ![b](/b.png) |") == ["table", "images: a = /a.png, b = /b.png"])
    }

    /// Loading it would tell another server that, and from where, the chat was read.
    @Test func fromTheWebAreLinks() throws {
        let blocks = Markdown.parse("See ![Logo](https://example.com/logo.png)")
        guard case .paragraph(let text) = try #require(blocks.first).content else { Issue.record("no paragraph"); return }
        #expect(blocks.count == 1)
        #expect(String(text.characters) == "See Logo")
        #expect(text.runs.contains { $0.link == URL(string: "https://example.com/logo.png") })
    }
}

@MainActor @Suite("Chat images") struct ChatImageTests {
    private struct Offline: Error {}

    private func chat(id: String = UUID().uuidString, answer: String = "Here:\n\n![Answer](/tmp/answer.png)", _ load: @escaping (ChatImage) async throws -> Data) async -> ChatModel {
        let mac = SavedMac(id: "images", name: "Mac", port: 1, hosts: [], fingerprint: "", deviceID: "", key: Data())
        let chat = ChatModel(session: MacSession(mac: mac) { _ in }, chatID: id)
        chat.sampleImage = load
        func text(_ text: String) -> JSON { ["type": "text", "text": JSON(text)] }
        func event(_ seq: Int, _ type: String, _ data: JSON) -> JSON { ["event": ["seq": JSON(seq), "type": JSON(type), "time": 0, "data": data]] }
        func image(_ id: String) -> JSON { ["type": "image", "attachment": ["attachmentId": JSON(id), "width": 4, "height": 2, "name": JSON(id + ".png")]] }
        await chat.loadPreview(["type": "snapshot", "firstSeq": 1, "hasMore": false, "records": [
            event(1, "user/message", ["content": [image("sent"), text("Look")]]),
            event(2, "assistant/message", ["message": ["content": [["type": "tool-call", "id": "shot", "name": "read_image", "arguments": "{}"]]]]),
            event(3, "tool/result", ["message": ["toolCallId": "shot", "isError": false, "content": [image("tool")]]]),
            event(4, "assistant/message", ["message": ["content": [text(answer)]]]),
        ]])
        return chat
    }

    @Test func openTogetherInTheOrderOfTheChat() async throws {
        let chat = await chat { _ in png() }
        let images = chat.items.flatMap(\.images)
        try #require(images.count == 3)
        // Loaded in any order, as they come into view.
        for image in images.reversed() { _ = try await chat.picture(image) }
        chat.open(images[1])
        #expect(chat.openedImages.map(\.lastPathComponent) == ["sent.png", "tool.png", "Answer.png"])
        #expect(chat.openedImage == chat.openedImages[1])
    }

    @Test func onlyLoadedOnesOpen() async throws {
        let chat = await chat { _ in png() }
        let images = chat.items.flatMap(\.images)
        chat.open(images[0])
        #expect(chat.openedImage == nil)
        _ = try await chat.picture(images[0])
        chat.open(images[0])
        #expect(chat.openedImages.count == 1)
    }

    /// The preview is small, and the original is what opens.
    @Test func areDrawnSmallAndOpenedWhole() async throws {
        let original = png(width: 3_000, height: 1_500)
        let chat = await chat { _ in original }
        let image = try #require(chat.items.flatMap(\.images).first)
        let picture = try await chat.picture(image)
        let drawn = try #require(picture.cgImage)
        #expect(max(drawn.width, drawn.height) <= 960)
        #expect(drawn.width == drawn.height * 2)
        chat.open(image)
        #expect(try Data(contentsOf: #require(chat.openedImage)) == original)
    }

    @Test func aFailedOneCanBeLoadedAgain() async throws {
        var isOffline = true
        let chat = await chat { _ in if isOffline { throw Offline() } else { png() } }
        let image = try #require(chat.items.flatMap(\.images).first)
        await #expect(throws: Offline.self) { _ = try await chat.picture(image) }
        isOffline = false
        _ = try await chat.picture(image)
        chat.open(image)
        #expect(chat.openedImage != nil)
    }

    @Test func theSameOneTwiceIsOneStop() async throws {
        let chat = await chat(answer: "![A](/tmp/a.png)\n\nAgain:\n\n![A](/tmp/a.png)") { _ in png() }
        let images = chat.items.flatMap(\.images)
        try #require(images.count == 4)
        for image in images { _ = try await chat.picture(image) }
        chat.open(images[3])
        #expect(chat.openedImages.count == 3)
        #expect(chat.openedImage.map(chat.openedImages.contains) == true)
    }

    @Test func areNotLoadedAgainWhenTheChatIsOpenedAgain() async throws {
        var loads = 0
        let id = UUID().uuidString
        for _ in 1...2 {
            let chat = await chat(id: id) { _ in loads += 1; return png() }
            for image in chat.items.flatMap(\.images) { _ = try await chat.picture(image) }
        }
        #expect(loads == 3)
    }

    @Test func whatIsNoImageFails() async throws {
        let chat = await chat { _ in Data("text".utf8) }
        let image = try #require(chat.items.flatMap(\.images).first)
        await #expect(throws: (any Error).self) { _ = try await chat.picture(image) }
        chat.open(image)
        #expect(chat.openedImage == nil)
    }
}

@Suite("Opened image") struct ImageFileTests {
    @Test func namesTheFileByWhatItHolds() async throws {
        let data = png()
        let file = try await ImageFile.write(data, name: "../photos/shot.jpg")
        #expect(file.lastPathComponent == "shot.png")
        #expect(try Data(contentsOf: file) == data)
        #expect(try await ImageFile.write(data, name: nil).pathExtension == "png")
    }

    @Test func keepsTwoOfTheSameName() async throws {
        let first = try await ImageFile.write(png(), name: "a.png")
        let second = try await ImageFile.write(png(), name: "a.png")
        #expect(first != second)
        #expect(FileManager.default.fileExists(atPath: first.path()))
    }

    @Test(arguments: [
        ("/a/b.png", "/a/b.png"), ("~/b.png", "/Users/me/b.png"), ("docs/b.png", "/work/docs/b.png"), ("./b.png", "/work/b.png"),
    ])
    func findsThePathOnTheComputer(written: String, path: String) {
        #expect(RemotePath.absolute(written, in: "/work", home: "/Users/me") == path)
    }
}

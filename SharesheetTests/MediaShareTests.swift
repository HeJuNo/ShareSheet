import Foundation
import SharesheetCore
import Testing

@testable import Sharesheet

@MainActor
struct MediaShareTests {
    @Test func attachmentURLsResolvesEveryFileInOrder() async throws {
        let env = try ModelEnv()
        let item = try await env.store.create(
            ItemDraft(type: .text, title: "Media", content: "x"), in: .unsorted)
        let first = env.base.appending(path: "first.jpg")
        let second = env.base.appending(path: "second.mp4")
        try Data([1, 2, 3]).write(to: first)
        try Data([4, 5, 6]).write(to: second)
        let saved = try await env.store.addMedia(
            from: [first, second], preferredNames: ["first.jpg", "second.mp4"], to: item.id
        ) { item, paths in item.media = paths }
        let model = env.model()
        await model.refresh()

        let urls = await model.attachmentURLs(saved.media)

        #expect(urls?.map(\.lastPathComponent) == ["first.jpg", "second.mp4"])
    }

    @Test func attachmentURLsIsNilWhenAnyFileIsMissing() async throws {
        let env = try ModelEnv()
        let item = try await env.store.create(
            ItemDraft(type: .text, title: "Media", content: "x"), in: .unsorted)
        let file = env.base.appending(path: "present.jpg")
        try Data([1, 2, 3]).write(to: file)
        let saved = try await env.store.addMedia(
            from: [file], preferredNames: ["present.jpg"], to: item.id
        ) { item, paths in item.media = paths }
        let model = env.model()
        await model.refresh()

        let urls = await model.attachmentURLs(saved.media + ["Unsorted/missing.jpg"])

        #expect(urls == nil)
    }
}

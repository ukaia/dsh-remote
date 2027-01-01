import Foundation
import Testing
import UIKit
@testable import DSHRemote

@Suite("Provider directory") struct ProviderDirectoryTests {
    /// Shortened from what DSH 0.4.0-rc.2 sends.
    private let directory: JSON = [
        ["provider": "deepseek-official", "displayName": "DeepSeek API", "settingsNs": "llm-deepseek", "settingsPath": []],
        ["provider": "deepseek-account", "displayName": "DeepSeek Account", "settingsNs": "llm-deepseek-account", "settingsPath": []],
        ["provider": "anthropic", "displayName": "anthropic", "settingsNs": "llm-pi-ai", "settingsPath": ["providers", "anthropic"], "declared": false,
         "nativeAuth": ["env": ["ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_API_KEY"], "oauth": true]],
        ["provider": "amazon-bedrock", "displayName": "amazon-bedrock", "settingsNs": "llm-pi-ai", "settingsPath": ["providers", "amazon-bedrock"], "declared": false,
         "baseURLEnv": ["AWS_REGION"], "nativeAuth": ["env": ["AWS_REGION", "AWS_PROFILE"], "oauth": false]],
        ["provider": "openai", "displayName": "openai", "settingsNs": "llm-pi-ai", "settingsPath": ["providers", "openai"], "declared": false,
         "nativeAuth": ["env": ["OPENAI_API_KEY"], "oauth": false]],
        ["provider": "openai-codex", "displayName": "openai-codex", "settingsNs": "llm-pi-ai", "settingsPath": ["providers", "openai-codex"], "declared": false,
         "nativeAuth": ["env": [], "oauth": true]],
        ["provider": "router", "displayName": "My Router", "settingsNs": "llm-pi-ai", "settingsPath": ["providers", "router"], "declared": true],
    ]

    private func settings(_ providers: JSON, writable: Bool = true) -> JSON {
        ["writable": .bool(writable), "namespaces": [
            ["ns": "llm-deepseek", "value": [:]], ["ns": "llm-deepseek-account", "value": [:]],
            ["ns": "llm-pi-ai", "revision": 7, "value": ["providers": providers], "schema": ["uid": 9, "refs": [
                "1": ["type": "const", "value": "openai-completions"], "2": ["type": "const", "value": "anthropic-messages"],
                "3": ["type": "union", "list": [1, 2]], "4": ["type": "object", "dict": ["api": 3]],
                "5": ["type": "dict", "inner": 4], "9": ["type": "object", "dict": ["providers": 5]],
            ]]],
        ]]
    }

    @Test func showsACatalogProviderOnceItIsSetUp() {
        let before = ProviderDirectory(directory: directory, settings: settings(["router": ["apiKeyEnv": "ROUTER_API_KEY"]]))
        #expect(before.configured.map(\.id) == ["deepseek-official", "deepseek-account", "router"])
        #expect(before.addable.map(\.id) == ["amazon-bedrock", "anthropic", "openai", "openai-codex"])

        let after = ProviderDirectory(directory: directory, settings: settings(["router": [:], "anthropic": ["apiKeyEnv": "ANTHROPIC_API_KEY"]]))
        #expect(after.configured.map(\.id) == ["deepseek-official", "deepseek-account", "anthropic", "router"])
        #expect(!after.addable.contains { $0.id == "anthropic" })
    }

    @Test func readsTheAPITypesAndRevisionFromTheSettings() {
        let result = ProviderDirectory(directory: directory, settings: settings([:]))
        #expect(result.protocols == ["openai-completions", "anthropic-messages"])
        #expect(result.revision == 7)
        #expect(ProviderDirectory(directory: directory, settings: ["namespaces": []]).protocols.isEmpty)
    }

    @Test func tellsWhereEachKeyComesFrom() throws {
        var result = ProviderDirectory(directory: directory, settings: settings([
            "anthropic": [:], "amazon-bedrock": [:], "openai": ["apiKeyEnv": "WORK_KEY"], "openai-codex": [:], "router": [:],
        ]))
        #expect(result.keyReferences == ["AMAZON_BEDROCK_API_KEY", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "AWS_PROFILE", "DEEPSEEK_API_KEY", "ROUTER_API_KEY", "WORK_KEY"])
        result.apply(keys: [
            "DEEPSEEK_API_KEY": ["configured": true, "source": "env", "writable": true], "WORK_KEY": ["configured": true, "source": "file", "writable": true],
            "AWS_PROFILE": ["configured": true, "source": "env", "writable": true], "AMAZON_BEDROCK_API_KEY": ["configured": false, "writable": true],
            "ANTHROPIC_API_KEY": ["configured": false, "writable": true], "ROUTER_API_KEY": ["configured": false, "writable": false],
        ])
        func provider(_ id: String) throws -> ModelProvider { try #require(result.providers.first { $0.id == id }) }
        #expect(try provider("deepseek-official").access == .computer)
        #expect(try provider("openai").access == .stored)
        #expect(try provider("amazon-bedrock").access == .computer)
        #expect(try provider("anthropic").access == .missing)
        #expect(try provider("anthropic").acceptsKey)
        #expect(try provider("openai-codex").access == .account)
        #expect(try !provider("openai-codex").acceptsKey)
        #expect(try !provider("router").acceptsKey)
    }

    @Test(arguments: [("minimax-cn", "MINIMAX_CN_API_KEY"), ("anthropic", "ANTHROPIC_API_KEY")])
    func namesKeysAsDSHDoes(id: String, reference: String) { #expect(ModelProvider.keyReference(for: id) == reference) }

    @Test func checksWhatIsTyped() {
        #expect(["a", "my-gateway", "r2-d2"].allSatisfy(ModelProvider.isValidID))
        #expect(!["", "2fast", "My-Gateway", "a--b", "a-", "a b"].contains(where: ModelProvider.isValidID))
        #expect(["sk-ant-api03-x_y", "ABCD=="].allSatisfy(ModelProvider.isValidKey))
        #expect(!["", "two words", "API_KEY=abc", "\"quoted\"", "schlüssel"].contains(where: ModelProvider.isValidKey))
        #expect(["https://gateway.example/v1", "http://127.0.0.1:8080"].allSatisfy(ModelProvider.isValidAddress))
        #expect(!["", "gateway.example", "ftp://gateway.example", "https://"].contains(where: ModelProvider.isValidAddress))
    }

    @Test func keepsWhatAnEndpointSaysAboutAModel() throws {
        let found = try #require(OfferedModel(["id": "a", "name": "Model A", "contextWindow": 1000, "inputModalities": ["text", "image"]]))
        #expect(found.entry == ["id": "a", "name": "Model A", "contextWindow": 1000, "input": ["text", "image"]])
        #expect(OfferedModel(id: "typed").entry == ["id": "typed"])
        #expect(OfferedModel(["name": "No id"]) == nil)
    }
}

@Suite("Opened image", .serialized) struct ImageFileTests {
    private var png: Data {
        UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 2, height: 2)) }
    }

    @Test func namesTheFileByWhatItHolds() throws {
        let data = png
        let file = try ImageFile.write(data, name: "../photos/shot.jpg")
        #expect(file.lastPathComponent == "shot.png")
        #expect(try Data(contentsOf: file) == data)
        #expect(try ImageFile.write(data, name: nil).pathExtension == "png")
    }

    @Test func keepsOnlyTheLastOne() throws {
        let first = try ImageFile.write(png, name: "a.png")
        let second = try ImageFile.write(png, name: "a.png")
        #expect(first != second)
        #expect(!FileManager.default.fileExists(atPath: first.path()))
        #expect(FileManager.default.fileExists(atPath: second.path()))
    }
}

//
//  ParakeetModelDirectoryTests.swift
//  TranscriptionTests
//
//  Pins where the model files actually go.
//
//  FluidAudio does not use the directory it is handed. It discards that
//  directory's LAST component and appends its own `Repo.folderName`, which
//  for Ultra is the Hugging Face slug with `-coreml` stripped by a `default`
//  branch. So `Models/parakeet-ultra-coreml` resolves to
//  `Models/parakeet-ultra`, the `-coreml` directory is never created, and
//  only the PARENT of what we pass is load-bearing.
//
//  Every expectation below is a LITERAL, deliberately. A test that re-derived
//  the answer through `AsrModels` or `Repo.folderName` would follow an
//  upstream rename in silence — and the failure it would be following is not
//  loud: readiness would simply keep reporting false, so the app would
//  re-download 630 MB on every launch while the real snapshot sat untouched
//  in a sibling folder. This is the same technique, and the same reasoning,
//  as the on-disk layout assertions in ModelDeliveryTests.
//

import EchoCore
import EchoCoreTestSupport
import FluidAudio
import Foundation
import Testing
import Transcription

@Suite("Parakeet model directory resolution")
struct ParakeetModelDirectoryTests {

    /// Ultra's single int8 build, spelled out rather than asked for.
    private static let requiredBundles = [
        "Preprocessor.mlmodelc",
        "Encoder.mlmodelc",
        "Decoder.mlmodelc",
        "JointDecisionv3.mlmodelc",
    ]
    private static let requiredFiles = ["parakeet_vocab.json"]

    /// The smallest compiled bundle FluidAudio counts as load-ready since
    /// 0.18: a `coremldata.bin` and a whole `model.mil` (one that ends in the
    /// brace closing its program). A bare directory, or one an interrupted
    /// download left without its program, is not ready — Core ML segfaults
    /// loading those instead of throwing.
    private static func writeBundle(named name: String, in directory: URL) throws {
        let bundle = directory.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try Data("coremldata".utf8).write(to: bundle.appending(path: "coremldata.bin"))
        try Data("program(1.0)\n{\n}\n".utf8).write(to: bundle.appending(path: "model.mil"))
    }

    @Test func theDirectoryHandedToTheLibraryKeepsTheRepoSlug() throws {
        let temporary = try TemporaryDirectory()
        defer { temporary.remove() }
        let root = temporary.url

        #expect(
            ParakeetModel.modelDirectory(in: root).lastPathComponent
                == "parakeet-ultra-coreml"
        )
    }

    @Test func theResolvedDirectoryDropsTheCoremlSuffix() throws {
        let temporary = try TemporaryDirectory()
        defer { temporary.remove() }
        let root = temporary.url

        #expect(ParakeetModel.resolvedModelDirectory(in: root).lastPathComponent == "parakeet-ultra")
        #expect(
            ParakeetModel.resolvedModelDirectory(in: root).path
                == root.appending(path: "parakeet-ultra").path
        )
    }

    /// The invariant that is invisible from both sides of the call: what we
    /// pass must sit INSIDE the models root, because its last component is
    /// thrown away. Passing the models root itself would land the files in a
    /// sibling of it.
    @Test func whatWePassSitsInsideTheModelsRoot() throws {
        let temporary = try TemporaryDirectory()
        defer { temporary.remove() }
        let root = temporary.url

        #expect(ParakeetModel.modelDirectory(in: root).deletingLastPathComponent().path == root.path)
        #expect(
            ParakeetModel.resolvedModelDirectory(in: root).deletingLastPathComponent().path
                == root.path
        )
    }

    /// The one that would catch an upstream rename: files placed at the
    /// literal resolved path must satisfy FluidAudio's own readiness check
    /// when it is asked about the directory we hand it.
    @Test func theLibraryFindsFilesAtTheResolvedPath() throws {
        let temporary = try TemporaryDirectory()
        defer { temporary.remove() }
        let root = temporary.url

        let resolved = root.appending(path: "parakeet-ultra", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: resolved, withIntermediateDirectories: true)
        for name in Self.requiredBundles {
            try Self.writeBundle(named: name, in: resolved)
        }
        for name in Self.requiredFiles {
            try Data().write(to: resolved.appending(path: name))
        }

        #expect(
            AsrModels.modelsExist(
                at: ParakeetModel.modelDirectory(in: root),
                version: .ultra,
                encoderPrecision: .int8
            )
        )
    }

    /// The v3 files a v1 install, or Echo before December 2026, left behind
    /// are not Ultra: readiness must not answer from them, or recording would
    /// start against a model the pass then fails to load.
    @Test func theRetiredV3FolderIsNotReadiness() throws {
        let temporary = try TemporaryDirectory()
        defer { temporary.remove() }
        let root = temporary.url

        let retired = root.appending(path: "parakeet-tdt-0.6b-v3", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: retired, withIntermediateDirectories: true)
        for name in Self.requiredBundles {
            try Self.writeBundle(named: name, in: retired)
        }
        for name in Self.requiredFiles {
            try Data().write(to: retired.appending(path: name))
        }

        #expect(
            AsrModels.modelsExist(
                at: ParakeetModel.modelDirectory(in: root),
                version: .ultra,
                encoderPrecision: .int8
            ) == false
        )
    }

    /// A bundle an interrupted download cut short — its directory there, its
    /// program not — is not ready either.
    @Test func aBundleWithoutItsProgramIsNotReady() throws {
        let temporary = try TemporaryDirectory()
        defer { temporary.remove() }
        let root = temporary.url

        let resolved = root.appending(path: "parakeet-ultra", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: resolved, withIntermediateDirectories: true)
        let cutName = "JointDecisionv3.mlmodelc"
        for name in Self.requiredBundles where name != cutName {
            try Self.writeBundle(named: name, in: resolved)
        }
        let cut = resolved.appending(path: cutName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cut, withIntermediateDirectories: true)
        try Data("coremldata".utf8).write(to: cut.appending(path: "coremldata.bin"))
        for name in Self.requiredFiles {
            try Data().write(to: resolved.appending(path: name))
        }

        #expect(
            AsrModels.modelsExist(
                at: ParakeetModel.modelDirectory(in: root),
                version: .ultra,
                encoderPrecision: .int8
            ) == false
        )
    }

    /// And the negative: an empty root is not ready, so readiness cannot be
    /// answered by the directory merely existing.
    @Test func anEmptyRootIsNotReady() throws {
        let temporary = try TemporaryDirectory()
        defer { temporary.remove() }
        let root = temporary.url

        #expect(
            AsrModels.modelsExist(
                at: ParakeetModel.modelDirectory(in: root),
                version: .ultra,
                encoderPrecision: .int8
            ) == false
        )
    }

    /// `readyModelDirectory()` is a pure disk check and returns the directory
    /// the library is handed, not the resolved one — the pass forwards it
    /// straight back to `AsrModels.load`.
    @Test func readyModelDirectoryAnswersFromDiskAlone() async throws {
        let temporary = try TemporaryDirectory()
        defer { temporary.remove() }
        let root = temporary.url

        let absent = ParakeetModel(modelsRoot: root)
        #expect(await absent.readyModelDirectory() == nil)

        let present = ParakeetModel(modelsRoot: root, modelsPresent: { true })
        #expect(await present.readyModelDirectory() == ParakeetModel.modelDirectory(in: root))
    }
}

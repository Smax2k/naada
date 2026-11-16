import Foundation
import XCTest
@testable import NaadaCore

final class RecordingCopyTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("naada-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ data: Data, as name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func neighbourTemporaryFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.hasPrefix(".naada-copy-") }
    }

    func testCopyWritesTheFileAndKeepsTheOriginal() throws {
        let source = try write(Data("original".utf8), as: "recording.mp3")
        let destination = root.appendingPathComponent("Saved.mp3")

        let copy = try RecordingCopy.copy(source, to: destination)

        XCTAssertEqual(copy, destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: source.path),
            "l'original n'est jamais déplacé ni supprimé"
        )
        XCTAssertEqual(try neighbourTemporaryFiles(), [])
    }

    func testExistingDestinationIsReplacedOnlyAfterACompleteCopy() throws {
        let source = try write(Data("new".utf8), as: "recording.mp3")
        let destination = try write(Data("old".utf8), as: "Saved.mp3")

        _ = try RecordingCopy.copy(source, to: destination)

        XCTAssertEqual(try Data(contentsOf: destination), Data("new".utf8))
        XCTAssertEqual(try Data(contentsOf: source), Data("new".utf8))
        XCTAssertEqual(try neighbourTemporaryFiles(), [])
    }

    func testFailedCopyLeavesAnExistingDestinationIntact() throws {
        let destination = try write(Data("old".utf8), as: "Saved.mp3")
        let missingSource = root.appendingPathComponent("gone.mp3")

        XCTAssertThrowsError(
            try RecordingCopy.copy(missingSource, to: destination)
        ) { error in
            XCTAssertEqual(error as? RecordingCopyError, .sourceMissing)
        }

        XCTAssertEqual(
            try Data(contentsOf: destination),
            Data("old".utf8),
            "une destination existante n'est jamais tronquée avant réussite"
        )
        XCTAssertEqual(try neighbourTemporaryFiles(), [])
    }

    func testCopyIntoAMissingDirectoryFailsWithoutTouchingTheOriginal() throws {
        let source = try write(Data("original".utf8), as: "recording.mp3")
        let destination = root
            .appendingPathComponent("absent", isDirectory: true)
            .appendingPathComponent("Saved.mp3")

        XCTAssertThrowsError(
            try RecordingCopy.copy(source, to: destination)
        ) { error in
            guard case .writeFailed = error as? RecordingCopyError else {
                return XCTFail("erreur attendue : writeFailed, reçue : \(error)")
            }
        }

        XCTAssertEqual(try Data(contentsOf: source), Data("original".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testCopyOntoAFolderIsRefused() throws {
        let source = try write(Data("original".utf8), as: "recording.mp3")
        let folder = root.appendingPathComponent("Dossier", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        XCTAssertThrowsError(try RecordingCopy.copy(source, to: folder)) { error in
            XCTAssertEqual(error as? RecordingCopyError, .destinationIsDirectory)
        }
        XCTAssertEqual(try Data(contentsOf: source), Data("original".utf8))
    }

    func testPreferredSaveDirectoryPrefersTheChosenFolder() throws {
        let chosen = root.appendingPathComponent("Chosen", isDirectory: true)
        let music = root.appendingPathComponent("Music", isDirectory: true)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        for folder in [chosen, music, downloads] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        XCTAssertEqual(
            RecordingCopy.preferredSaveDirectory(
                chosenFolder: chosen,
                musicDirectory: music,
                downloadsDirectory: downloads
            ),
            chosen
        )

        let missing = root.appendingPathComponent("Missing", isDirectory: true)
        XCTAssertEqual(
            RecordingCopy.preferredSaveDirectory(
                chosenFolder: missing,
                musicDirectory: music,
                downloadsDirectory: downloads
            ),
            music,
            "un dossier choisi disparu laisse la place à Musique"
        )
        XCTAssertEqual(
            RecordingCopy.preferredSaveDirectory(
                chosenFolder: nil,
                musicDirectory: nil,
                downloadsDirectory: downloads
            ),
            downloads
        )
        XCTAssertNil(
            RecordingCopy.preferredSaveDirectory(
                chosenFolder: nil,
                musicDirectory: nil,
                downloadsDirectory: nil
            )
        )
    }
}

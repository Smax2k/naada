import Foundation
import XCTest
@testable import NaadaCore

final class RecordingStartGuardTests: XCTestCase {
    private var root: URL!
    private var workspace: URL!
    private var chosenFolder: URL!

    override func setUpWithError() throws {
        let fileManager = FileManager.default
        root = fileManager.temporaryDirectory
            .appendingPathComponent("naada-guard-\(UUID().uuidString)", isDirectory: true)
        let workspaceDirectory = root.appendingPathComponent(
            "com.naada.recorder",
            isDirectory: true
        )
        let chosenDirectory = root.appendingPathComponent(
            "Recordings",
            isDirectory: true
        )
        for folder in [workspaceDirectory, chosenDirectory] {
            try fileManager.createDirectory(
                at: folder,
                withIntermediateDirectories: true
            )
        }
        workspace = workspaceDirectory
        chosenFolder = chosenDirectory
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func createFile(in folder: URL, named name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data([1])))
        return url
    }

    func testUnsavedWorkspaceFileAsksForConfirmation() throws {
        let file = try createFile(in: workspace, named: "previous.mp3")

        XCTAssertTrue(
            RecordingStartGuard.needsUnsavedConfirmation(
                outputURL: file,
                workspace: workspace,
                existsElsewhere: false
            )
        )
    }

    func testFileThatExistsElsewhereNeverAsks() throws {
        let file = try createFile(in: workspace, named: "previous.mp3")

        XCTAssertFalse(
            RecordingStartGuard.needsUnsavedConfirmation(
                outputURL: file,
                workspace: workspace,
                existsElsewhere: true
            ),
            "un fichier envoyé ou copié ne bloque plus le démarrage"
        )
    }

    func testMissingFileNeverAsks() {
        let file = workspace.appendingPathComponent("gone.mp3")

        XCTAssertFalse(
            RecordingStartGuard.needsUnsavedConfirmation(
                outputURL: file,
                workspace: workspace,
                existsElsewhere: false
            )
        )
    }

    func testFileInTheChosenFolderNeverAsks() throws {
        let file = try createFile(in: chosenFolder, named: "previous.mp3")

        XCTAssertFalse(
            RecordingStartGuard.needsUnsavedConfirmation(
                outputURL: file,
                workspace: workspace,
                existsElsewhere: false
            ),
            "un fichier du dossier choisi par l'utilisateur ne déclenche jamais l'alerte"
        )
        XCTAssertFalse(
            RecordingStartGuard.needsUnsavedConfirmation(
                outputURL: file,
                workspace: nil,
                existsElsewhere: false
            )
        )
    }

    func testAbsentInputsNeverAsk() {
        XCTAssertFalse(
            RecordingStartGuard.needsUnsavedConfirmation(
                outputURL: nil,
                workspace: workspace,
                existsElsewhere: false
            )
        )
        XCTAssertFalse(
            RecordingStartGuard.needsUnsavedConfirmation(
                outputURL: workspace.appendingPathComponent("previous.mp3"),
                workspace: nil,
                existsElsewhere: false
            )
        )
    }
}

import Foundation
import XCTest
@testable import NaadaCore

final class CaptureSourceSelectionTests: XCTestCase {
    private let chrome = RememberedSource(bundleIdentifier: "com.google.Chrome", name: "Google Chrome")
    private let safari = RememberedSource(bundleIdentifier: "com.apple.Safari", name: "Safari")
    private let usbMicrophone = MicrophoneChoice.selected(
        uid: "AppleUSBAudioEngine:Micro:1234",
        name: "Micro USB"
    )
    private let outputFolder = "/tmp/naada-capture"

    private func decision(
        _ selection: CaptureSourceSelection,
        outputFolderPath: String? = "/tmp/naada-capture",
        apiOutputURLText: String? = nil,
        applications: [RememberedSource] = [],
        microphones: [MicrophoneChoice] = []
    ) -> CaptureStartDecision {
        selection.startDecision(
            outputFolderPath: outputFolderPath,
            apiOutputURLText: apiOutputURLText,
            isApplicationAvailable: { applications.contains($0) },
            isMicrophoneAvailable: { microphones.contains($0) }
        )
    }

    // MARK: - Trois modes autorisés

    func testMicrophoneOnlyIsAllowed() {
        let selection = CaptureSourceSelection(microphone: usbMicrophone)

        XCTAssertEqual(
            decision(selection, microphones: [usbMicrophone]),
            .allowed
        )
    }

    func testApplicationOnlyIsAllowed() {
        let selection = CaptureSourceSelection(application: chrome)

        XCTAssertEqual(
            decision(selection, applications: [chrome]),
            .allowed
        )
    }

    func testApplicationAndMicrophoneTogetherAreAllowed() {
        let selection = CaptureSourceSelection(application: chrome, microphone: usbMicrophone)

        XCTAssertEqual(
            decision(selection, applications: [chrome], microphones: [usbMicrophone]),
            .allowed
        )
    }

    // MARK: - Refus explicites

    func testBothSourcesMissingIsRefusedWithoutQueryingAvailability() {
        var applicationQueries = 0
        var microphoneQueries = 0

        let result = CaptureSourceSelection().startDecision(
            outputFolderPath: outputFolder,
            isApplicationAvailable: { _ in
                applicationQueries += 1
                return true
            },
            isMicrophoneAvailable: { _ in
                microphoneQueries += 1
                return true
            }
        )

        XCTAssertEqual(result, .noSourceSelected)
        XCTAssertEqual(applicationQueries, 0)
        XCTAssertEqual(microphoneQueries, 0)
    }

    func testUnavailableApplicationBlocksEvenWhenMicrophoneIsAvailable() {
        let selection = CaptureSourceSelection(application: chrome, microphone: usbMicrophone)

        XCTAssertEqual(
            decision(selection, applications: [], microphones: [usbMicrophone]),
            .applicationUnavailable(chrome),
            "aucun repli sur le microphone quand l'application choisie manque"
        )
    }

    func testUnavailableMicrophoneBlocksEvenWhenApplicationIsAvailable() {
        let selection = CaptureSourceSelection(application: chrome, microphone: usbMicrophone)

        XCTAssertEqual(
            decision(selection, applications: [chrome], microphones: []),
            .microphoneUnavailable(usbMicrophone),
            "aucun repli sur l'application quand le microphone choisi manque"
        )
    }

    func testUnavailableSystemDefaultMicrophoneIsRefused() {
        let selection = CaptureSourceSelection(application: chrome, microphone: .systemDefault)

        XCTAssertEqual(
            decision(selection, applications: [chrome], microphones: []),
            .microphoneUnavailable(.systemDefault)
        )
    }

    func testAbsentMicrophoneIsNeverQueried() {
        var microphoneQueries = 0

        let result = CaptureSourceSelection(application: chrome).startDecision(
            outputFolderPath: outputFolder,
            isApplicationAvailable: { _ in true },
            isMicrophoneAvailable: { _ in
                microphoneQueries += 1
                return true
            }
        )

        XCTAssertEqual(result, .allowed)
        XCTAssertEqual(microphoneQueries, 0)
    }

    func testMissingOrBlankOutputFolderAndAPIOutputIsRefused() {
        let selection = CaptureSourceSelection(microphone: usbMicrophone)

        XCTAssertEqual(
            decision(selection, outputFolderPath: nil, microphones: [usbMicrophone]),
            .destinationMissing
        )
        XCTAssertEqual(
            decision(selection, outputFolderPath: "", microphones: [usbMicrophone]),
            .destinationMissing
        )
        XCTAssertEqual(
            decision(selection, outputFolderPath: "   ", microphones: [usbMicrophone]),
            .destinationMissing
        )
    }

    func testValidAPIOutputIsEnoughWithoutFolder() {
        let selection = CaptureSourceSelection(microphone: usbMicrophone)

        XCTAssertEqual(
            decision(
                selection,
                outputFolderPath: nil,
                apiOutputURLText: "https://example.com/receive/token",
                microphones: [usbMicrophone]
            ),
            .allowed
        )
        XCTAssertEqual(
            decision(
                selection,
                outputFolderPath: "   ",
                apiOutputURLText: "http://localhost:8787/upload",
                microphones: [usbMicrophone]
            ),
            .allowed
        )
    }

    func testInvalidOrBlankAPIOutputDoesNotReplaceFolder() {
        let selection = CaptureSourceSelection(microphone: usbMicrophone)

        for raw in [nil, "", "   ", "not a URL", "http://example.com/upload"] {
            XCTAssertEqual(
                decision(
                    selection,
                    outputFolderPath: nil,
                    apiOutputURLText: raw,
                    microphones: [usbMicrophone]
                ),
                .destinationMissing,
                "une URL API invalide ne doit pas autoriser le démarrage"
            )
        }
    }

    func testFolderIsEnoughEvenWithInvalidAPIOutput() {
        let selection = CaptureSourceSelection(microphone: usbMicrophone)

        XCTAssertEqual(
            decision(
                selection,
                outputFolderPath: outputFolder,
                apiOutputURLText: "not a URL",
                microphones: [usbMicrophone]
            ),
            .allowed
        )
    }

    func testUnavailableSourceIsReportedBeforeMissingFolder() {
        let selection = CaptureSourceSelection(application: chrome)

        XCTAssertEqual(
            decision(selection, outputFolderPath: nil),
            .applicationUnavailable(chrome)
        )
    }

    // MARK: - Dossier de travail temporaire

    func testWorkspaceFolderIsUnderTheBundleIdentifier() {
        let caches = URL(fileURLWithPath: "/Users/me/Library/Caches", isDirectory: true)

        XCTAssertEqual(
            RemoteUploadWorkspace.folder(
                in: caches,
                bundleIdentifier: "com.naada.recorder"
            ).path,
            "/Users/me/Library/Caches/com.naada.recorder"
        )
        XCTAssertEqual(
            RemoteUploadWorkspace.folder(in: caches, bundleIdentifier: nil).path,
            "/Users/me/Library/Caches/Naada"
        )
        XCTAssertEqual(
            RemoteUploadWorkspace.folder(in: caches, bundleIdentifier: "  ").path,
            "/Users/me/Library/Caches/Naada"
        )
    }

    func testWorkspaceContainsOnlyItsOwnChildren() {
        let workspace = URL(
            fileURLWithPath: "/Users/me/Library/Caches/com.naada.recorder",
            isDirectory: true
        )

        XCTAssertTrue(
            RemoteUploadWorkspace.contains(
                URL(fileURLWithPath: "/Users/me/Library/Caches/com.naada.recorder/2026 11 16 Meeting.mp3"),
                in: workspace
            )
        )
        XCTAssertFalse(
            RemoteUploadWorkspace.contains(workspace, in: workspace),
            "le dossier de travail lui-même n'est pas un fichier à supprimer"
        )
        XCTAssertFalse(
            RemoteUploadWorkspace.contains(
                URL(fileURLWithPath: "/Users/me/Library/Caches/com.naada.recorder-other/Meeting.mp3"),
                in: workspace
            )
        )
        XCTAssertFalse(
            RemoteUploadWorkspace.contains(
                URL(fileURLWithPath: "/Users/me/Recordings/Meeting.mp3"),
                in: workspace
            )
        )
    }

    func testWorkspaceRemovalRefusesFilesOutsideIt() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("naada-workspace-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("com.naada.recorder", isDirectory: true)
        let inside = workspace.appendingPathComponent("inside.mp3")
        let outside = root.appendingPathComponent("outside.mp3")
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        XCTAssertTrue(fileManager.createFile(atPath: inside.path, contents: Data([1])))
        XCTAssertTrue(fileManager.createFile(atPath: outside.path, contents: Data([2])))

        XCTAssertFalse(
            RemoteUploadWorkspace.removeFile(outside, in: workspace),
            "un fichier hors du dossier de travail ne doit jamais être supprimé"
        )
        XCTAssertTrue(fileManager.fileExists(atPath: outside.path))

        XCTAssertTrue(RemoteUploadWorkspace.removeFile(inside, in: workspace))
        XCTAssertFalse(fileManager.fileExists(atPath: inside.path))
    }

    // MARK: - MicrophoneChoice

    func testMicrophoneChoiceRoundTripsThroughCodable() throws {
        let choices: [MicrophoneChoice] = [
            .none,
            .systemDefault,
            .selected(uid: "AppleUSBAudioEngine:Micro:1234", name: "Micro USB")
        ]

        for choice in choices {
            let data = try JSONEncoder().encode(choice)
            XCTAssertEqual(try JSONDecoder().decode(MicrophoneChoice.self, from: data), choice)
        }
    }

    func testMissingMicrophoneKindDecodesToNone() throws {
        let data = Data("{}".utf8)

        XCTAssertEqual(try JSONDecoder().decode(MicrophoneChoice.self, from: data), .none)
    }

    func testSelectedMicrophoneWithoutUIDDecodesToNone() throws {
        let data = Data(#"{"kind":"selected","name":"Micro sans UID"}"#.utf8)

        XCTAssertEqual(try JSONDecoder().decode(MicrophoneChoice.self, from: data), .none)
    }
}

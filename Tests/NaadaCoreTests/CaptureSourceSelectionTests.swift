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
    private func decision(
        _ selection: CaptureSourceSelection,
        applications: [RememberedSource] = [],
        microphones: [MicrophoneChoice] = []
    ) -> CaptureStartDecision {
        selection.startDecision(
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
            isApplicationAvailable: { _ in true },
            isMicrophoneAvailable: { _ in
                microphoneQueries += 1
                return true
            }
        )

        XCTAssertEqual(result, .allowed)
        XCTAssertEqual(microphoneQueries, 0)
    }

    // MARK: - Aucune destination obligatoire

    func testStartIsAllowedWithoutFolderOrAPIOutput() {
        let selection = CaptureSourceSelection(microphone: usbMicrophone)

        XCTAssertEqual(
            decision(selection, microphones: [usbMicrophone]),
            .allowed,
            "sans dossier ni sortie API, le démarrage reste autorisé"
        )
    }

    func testStartIsAllowedForApplicationOnlyWithoutDestination() {
        let selection = CaptureSourceSelection(application: chrome)

        XCTAssertEqual(
            decision(selection, applications: [chrome]),
            .allowed
        )
    }

    func testUnavailableSourceIsReportedWithoutDestination() {
        let selection = CaptureSourceSelection(application: chrome)

        XCTAssertEqual(
            decision(selection),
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

    func testWorkspaceRemovalNeedsTheFileToExistElsewhere() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("naada-redundant-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("com.naada.recorder", isDirectory: true)
        let kept = workspace.appendingPathComponent("kept.mp3")
        let outside = root.appendingPathComponent("outside.mp3")
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        XCTAssertTrue(fileManager.createFile(atPath: kept.path, contents: Data([1])))
        XCTAssertTrue(fileManager.createFile(atPath: outside.path, contents: Data([2])))

        XCTAssertFalse(
            RemoteUploadWorkspace.removeWhenRedundant(
                kept,
                in: workspace,
                existsElsewhere: false
            ),
            "un fichier jamais envoyé ni copié est conservé"
        )
        XCTAssertTrue(fileManager.fileExists(atPath: kept.path))

        XCTAssertFalse(
            RemoteUploadWorkspace.removeWhenRedundant(
                outside,
                in: workspace,
                existsElsewhere: true
            ),
            "même redondant, un fichier hors du dossier de travail n'est jamais supprimé"
        )
        XCTAssertTrue(fileManager.fileExists(atPath: outside.path))

        XCTAssertTrue(
            RemoteUploadWorkspace.removeWhenRedundant(
                kept,
                in: workspace,
                existsElsewhere: true
            )
        )
        XCTAssertFalse(fileManager.fileExists(atPath: kept.path))
    }

    func testWorkspaceRemovalWithoutFileOrFolderDoesNothing() {
        let workspace = URL(fileURLWithPath: "/tmp/naada-workspace", isDirectory: true)
        let file = workspace.appendingPathComponent("kept.mp3")

        XCTAssertFalse(
            RemoteUploadWorkspace.removeWhenRedundant(
                nil,
                in: workspace,
                existsElsewhere: true
            )
        )
        XCTAssertFalse(
            RemoteUploadWorkspace.removeWhenRedundant(
                file,
                in: nil,
                existsElsewhere: true
            )
        )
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

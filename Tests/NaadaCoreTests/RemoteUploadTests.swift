import Foundation
import XCTest
@testable import NaadaCore

final class RemoteUploadTests: XCTestCase {
    private let endpointText = "https://example.invalid/api/audios/ingest/abc"

    // MARK: - Validation de l'URL

    func testHTTPSURLIsAccepted() throws {
        let url = try RemoteUploadEndpoint.validate(endpointText)

        XCTAssertEqual(url.absoluteString, endpointText)
    }

    func testSurroundingWhitespaceIsIgnored() throws {
        let url = try RemoteUploadEndpoint.validate("  \(endpointText)\n")

        XCTAssertEqual(url.absoluteString, endpointText)
    }

    func testEmptyURLIsRefused() {
        XCTAssertThrowsError(try RemoteUploadEndpoint.validate("   ")) { error in
            XCTAssertEqual(error as? RemoteUploadError, .emptyURL)
        }
    }

    func testRelativeURLIsRefused() {
        XCTAssertThrowsError(try RemoteUploadEndpoint.validate("not a url")) { error in
            XCTAssertEqual(error as? RemoteUploadError, .malformedURL)
        }
    }

    func testHTTPIsRefusedOutsideLocalhost() {
        XCTAssertThrowsError(
            try RemoteUploadEndpoint.validate("http://example.invalid/api/audios/ingest/abc")
        ) { error in
            XCTAssertEqual(error as? RemoteUploadError, .insecureScheme)
        }
    }

    func testAnotherSchemeIsRefused() {
        XCTAssertThrowsError(
            try RemoteUploadEndpoint.validate("ftp://example.invalid/api/audios/ingest/abc")
        ) { error in
            XCTAssertEqual(error as? RemoteUploadError, .insecureScheme)
        }
    }

    func testHTTPLocalhostIsAcceptedForTests() throws {
        let localhost = try RemoteUploadEndpoint.validate("http://localhost:8080/api/audios/ingest/abc")
        let loopback = try RemoteUploadEndpoint.validate("http://127.0.0.1:8080/api/audios/ingest/abc")

        XCTAssertEqual(localhost.host, "localhost")
        XCTAssertEqual(loopback.host, "127.0.0.1")
    }

    func testHostlessURLIsRefused() {
        XCTAssertThrowsError(try RemoteUploadEndpoint.validate("https://")) { error in
            XCTAssertEqual(error as? RemoteUploadError, .missingHost)
        }
    }

    // MARK: - Requête

    func testRequestIsAPutWithStreamedFileHeaders() throws {
        let endpoint = try RemoteUploadEndpoint.validate(endpointText)
        let fileURL = URL(fileURLWithPath: "/tmp/2026 11 12 Réunion.mp3")
        let request = RemoteUploadRequest(
            endpoint: endpoint,
            title: "Réunion budget/2027 & suite",
            fileName: fileURL.lastPathComponent,
            durationSeconds: 125,
            fileURL: fileURL
        )

        let urlRequest = request.urlRequest()

        XCTAssertEqual(urlRequest.httpMethod, "PUT")
        XCTAssertEqual(urlRequest.url, endpoint)
        XCTAssertEqual(
            urlRequest.value(forHTTPHeaderField: "Content-Type"),
            "audio/mpeg"
        )
        XCTAssertEqual(
            urlRequest.value(forHTTPHeaderField: "X-Naada-Title"),
            "R%C3%A9union%20budget%2F2027%20%26%20suite"
        )
        XCTAssertEqual(
            urlRequest.value(forHTTPHeaderField: "X-Naada-Filename"),
            "2026%2011%2012%20R%C3%A9union.mp3"
        )
        XCTAssertEqual(
            urlRequest.value(forHTTPHeaderField: "X-Naada-Duration"),
            "125"
        )
        XCTAssertNil(urlRequest.httpBody, "le corps vient du fichier, jamais de la mémoire")
    }

    func testDurationHeaderIsOmittedWhenUnknown() throws {
        let endpoint = try RemoteUploadEndpoint.validate(endpointText)
        let request = RemoteUploadRequest(
            endpoint: endpoint,
            title: "Sans durée",
            fileName: "fichier.mp3",
            durationSeconds: nil,
            fileURL: URL(fileURLWithPath: "/tmp/fichier.mp3")
        )

        XCTAssertNil(
            request.urlRequest().value(forHTTPHeaderField: "X-Naada-Duration")
        )
    }

    func testHeaderEncodingKeepsUnreservedCharacters() {
        XCTAssertEqual(
            RemoteUploadRequest.percentEncodedHeaderValue("Naada-1.0_ok~test"),
            "Naada-1.0_ok~test"
        )
    }

    // MARK: - Statuts

    func testLigerieUsesMultipartOnlyAboveTheEdgeLimit() throws {
        let endpoint = try RemoteUploadEndpoint.validate(
            "https://amisdelaligerie.fr/api/audios/ingest/test"
        )
        XCTAssertFalse(RemoteUploadEndpoint.requiresMultipart(100_000_000, for: endpoint))
        XCTAssertTrue(RemoteUploadEndpoint.requiresMultipart(100_000_001, for: endpoint))
        XCTAssertTrue(RemoteUploadEndpoint.requiresMultipart(126_364_032, for: endpoint))
    }

    func testLigerieLimitDoesNotApplyToUnrelatedEndpoints() throws {
        for raw in [
            "https://example.test/api/audios/ingest/test",
            "https://amisdelaligerie.fr/other",
        ] {
            let endpoint = try RemoteUploadEndpoint.validate(raw)
            XCTAssertFalse(RemoteUploadEndpoint.requiresMultipart(126_364_032, for: endpoint))
        }
    }

    func testOnly201IsASuccess() {
        XCTAssertNil(RemoteUploadResponse.error(forStatus: 201))
        XCTAssertEqual(
            RemoteUploadResponse.error(forStatus: 200),
            .unexpectedStatus(200)
        )
    }

    func testKnownStatusesMapToTypedErrors() {
        XCTAssertEqual(RemoteUploadResponse.error(forStatus: 404), .invalidLink)
        XCTAssertEqual(RemoteUploadResponse.error(forStatus: 413), .fileTooLarge)
        XCTAssertEqual(RemoteUploadResponse.error(forStatus: 415), .unsupportedFormat)
        XCTAssertEqual(
            RemoteUploadResponse.error(forStatus: 500),
            .unexpectedStatus(500)
        )
    }

    // MARK: - État d'envoi

    func testProgressIsClampedBetweenZeroAndOne() {
        XCTAssertEqual(UploadState.progress(-0.5), .uploading(progress: 0))
        XCTAssertEqual(UploadState.progress(0.42), .uploading(progress: 0.42))
        XCTAssertEqual(UploadState.progress(2), .uploading(progress: 1))

        XCTAssertEqual(UploadState.progress(0.42).fraction, 0.42)
        XCTAssertTrue(UploadState.progress(0.42).isUploading)
        XCTAssertFalse(UploadState.succeeded.isUploading)
        XCTAssertNil(UploadState.failed(.transport).fraction)
    }

    // MARK: - Trousseau (faux magasin)

    func testSettingsStoreRoundTripsTheURLThroughTheSecretStore() throws {
        let secrets = FakeSecretStore()
        let store = RemoteUploadSettingsStore(secrets: secrets)

        try store.saveURLText("  \(endpointText)\n")

        XCTAssertEqual(secrets.values[RemoteUploadSettingsStore.account], endpointText)
        XCTAssertEqual(try store.loadURLText(), endpointText)
        XCTAssertEqual(RemoteUploadSettingsStore.account, "reception-url")
    }

    func testClearingTheURLRemovesTheSecret() throws {
        let secrets = FakeSecretStore()
        let store = RemoteUploadSettingsStore(secrets: secrets)
        try store.saveURLText(endpointText)

        try store.saveURLText("   ")

        XCTAssertNil(secrets.values[RemoteUploadSettingsStore.account])
        XCTAssertEqual(try store.loadURLText(), "")
    }

    func testKeychainFailureSurfacesInsteadOfBeingSwallowed() {
        let secrets = FakeSecretStore()
        secrets.failure = SecretStoreError(status: -34018)
        let store = RemoteUploadSettingsStore(secrets: secrets)

        XCTAssertThrowsError(try store.saveURLText(endpointText))
        XCTAssertThrowsError(try store.loadURLText())
    }

    // MARK: - Compte Trousseau et hôte d'un preset

    func testPresetAccountIsDistinctFromTheCurrentReceptionURL() {
        let presetID = UUID(uuidString: "AABBCCDD-1122-3344-5566-778899AABBCC")!

        XCTAssertEqual(
            PresetAPIOutput.account(for: presetID),
            "preset-aabbccdd-1122-3344-5566-778899aabbcc"
        )
        XCTAssertNotEqual(
            PresetAPIOutput.account(for: presetID),
            RemoteUploadSettingsStore.account
        )
    }

    func testPresetAPIOutputHostNeverIncludesPathOrToken() throws {
        let host = PresetAPIOutput.host(in: endpointText)

        XCTAssertEqual(host, "example.invalid")
        XCTAssertFalse(host?.contains("audios") ?? true)
        XCTAssertFalse(host?.contains("abc") ?? true)
        XCTAssertNil(PresetAPIOutput.host(in: "   "))
        XCTAssertNil(PresetAPIOutput.host(in: "not a url"))
    }

    func testPresetAPIOutputStoreRoundTripsThroughTheSecretStore() throws {
        let secrets = FakeSecretStore()
        let store = PresetAPIOutputStore(secrets: secrets)
        let presetID = UUID()

        try store.setURLText("  \(endpointText)\n", for: presetID)

        XCTAssertEqual(
            secrets.values[PresetAPIOutput.account(for: presetID)],
            endpointText
        )
        XCTAssertEqual(try store.urlText(for: presetID), endpointText)
        XCTAssertEqual(
            secrets.values[RemoteUploadSettingsStore.account],
            nil,
            "l'élément du preset ne doit pas écraser la sortie API courante"
        )

        try store.removeURL(for: presetID)
        XCTAssertNil(try store.urlText(for: presetID))
    }
}

/// Magasin de secret en mémoire : les tests n'ouvrent jamais le vrai Trousseau.
private final class FakeSecretStore: SecretStore {
    var values: [String: String] = [:]
    var failure: SecretStoreError?

    func secret(for account: String) throws -> String? {
        if let failure {
            throw failure
        }
        return values[account]
    }

    func setSecret(_ value: String?, for account: String) throws {
        if let failure {
            throw failure
        }
        values[account] = value
    }
}

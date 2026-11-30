import Foundation
import os
import XCTest
@testable import Naada
import NaadaCore

final class LigerieUploadLiveTests: XCTestCase {
    func testOriginalMP3TransfersThroughNaadaService() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(
            env["NAADA_LIVE_UPLOAD"] == "1",
            "Live test disabled: it sends a real recording to the Ligerie ingest API."
        )

        guard let path = env["NAADA_ORIGINAL_MP3"], !path.isEmpty else {
            XCTFail("Configure NAADA_ORIGINAL_MP3.")
            return
        }
        let rawEndpoint = try env["NAADA_INGEST_URL"] ?? RemoteUploadSettingsStore().loadURLText()
        let endpoint = try RemoteUploadEndpoint.validate(rawEndpoint)
        let file = URL(fileURLWithPath: path)
        let size = try XCTUnwrap(file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        guard RemoteUploadEndpoint.requiresMultipart(Int64(size), for: endpoint),
              file.pathExtension.lowercased() == "mp3" else {
            XCTFail("This test requires an original MP3 over 100 MB and the Ligerie ingest URL.")
            return
        }

        let request = RemoteUploadRequest(
            endpoint: endpoint,
            title: file.deletingPathExtension().lastPathComponent,
            fileName: file.lastPathComponent,
            durationSeconds: env["NAADA_DURATION_SECONDS"].flatMap(Int.init),
            fileURL: file
        )

        // Same service, default URLSession and request type as RecorderViewModel.
        // An intermediate value is only reported after a part was accepted.
        let transferredPart = OSAllocatedUnfairLock(initialState: false)
        try await RemoteUploadService().upload(request) { progress in
            if progress > 0 && progress < 1 {
                transferredPart.withLock { $0 = true }
            }
        }
        XCTAssertTrue(
            transferredPart.withLock { $0 },
            "The API accepted the request without transferring any part (already imported)."
        )
    }
}

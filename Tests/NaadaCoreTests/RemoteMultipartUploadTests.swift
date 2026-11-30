import CryptoKit
import Foundation
import XCTest
@testable import NaadaCore

final class RemoteMultipartUploadTests: XCTestCase {
    func testExistingRecordingDoesNotUploadAnyPart() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MultipartTestProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "https://example.test/ingest/fake"))
        let request = RemoteUploadRequest(
            endpoint: endpoint, title: "Test", fileName: "test.mp3", fileURL: file
        )
        let begin = expectation(description: "server identifies an existing session")
        let sent = expectation(description: "valid receipt marks the upload as done")
        MultipartTestProtocol.handler = { request in
            guard request.httpMethod == "POST", request.url?.path == "/ingest/fake/multipart" else {
                XCTFail("An already imported recording must not be sent again")
                return (500, "{}")
            }
            begin.fulfill()
            return (200, #"{"item":{"id":"existing-session"}}"#)
        }
        defer { MultipartTestProtocol.handler = nil }

        try await RemoteMultipartUpload(session: session).upload(request, totalBytes: 1) {
            if $0 == 1 { sent.fulfill() }
        }
        await fulfillment(of: [begin, sent], timeout: 1, enforceOrder: true)
    }

    func test126MBRecordingReassemblesWithoutChanges() async throws {
        let partSize = RemoteUploadEndpoint.multipartPartBytes
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let totalBytes = 126_364_032
        let partCount = (totalBytes + partSize - 1) / partSize
        let lengths = (0..<partCount).map { min(partSize, totalBytes - $0 * partSize) }
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try FileHandle(forWritingTo: file)
        var sha = SHA256()
        for (index, length) in lengths.enumerated() {
            let block = Data(repeating: UInt8(index), count: length)
            sha.update(data: block)
            try writer.write(contentsOf: block)
        }
        try writer.close()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MultipartTestProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let endpoint = try XCTUnwrap(URL(string: "https://example.test/ingest/fake"))
        let upload = RemoteUploadRequest(
            endpoint: endpoint, title: "Séance test", fileName: "test.mp3", fileURL: file
        )
        let digest = sha.finalize().map { String(format: "%02x", $0) }.joined()
        let begin = expectation(description: "metadata and deduplication digest")
        let blocks = lengths.indices.map { expectation(description: "part \($0 + 1)") }
        let complete = expectation(description: "R2 completion manifest")
        let sent = expectation(description: "100% after completion")

        MultipartTestProtocol.handler = { request in
            let path = request.url?.path
            switch (request.httpMethod, path) {
            case ("POST", "/ingest/fake/multipart"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Naada-Size"), String(totalBytes))
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Naada-Source-Id"), digest)
                begin.fulfill()
                return (201, #"{"uploadId":"opaque_ticket"}"#)
            case ("PUT", let path?) where path.hasPrefix("/ingest/fake/multipart/opaque_ticket/"):
                let part = try XCTUnwrap(path.split(separator: "/").last.flatMap { Int($0) })
                let index = part - 1
                let length = try XCTUnwrap(lengths.indices.contains(index) ? lengths[index] : nil)
                XCTAssertEqual(try MultipartTestProtocol.body(request), Data(repeating: UInt8(index), count: length))
                blocks[index].fulfill()
                return (200, #"{"partNumber":\#(part),"etag":"part-\#(part)"}"#)
            case ("POST", "/ingest/fake/multipart/opaque_ticket/complete"):
                let json = try JSONSerialization.jsonObject(with: MultipartTestProtocol.body(request))
                let manifest = json as? [String: [[String: AnyHashable]]]
                XCTAssertEqual(manifest?["parts"], (1...partCount).map {
                    ["partNumber": $0, "etag": "part-\($0)"]
                })
                complete.fulfill()
                return (201, #"{"item":{"id":"session-test"}}"#)
            default:
                XCTFail("Unexpected multipart request")
                return (500, "{}")
            }
        }
        defer { MultipartTestProtocol.handler = nil }

        try await RemoteMultipartUpload(session: session).upload(upload, totalBytes: Int64(totalBytes)) {
            if $0 == 1 { sent.fulfill() }
        }
        await fulfillment(of: [begin] + blocks + [complete, sent], timeout: 1, enforceOrder: true)
        let original = try Data(contentsOf: file, options: .mappedIfSafe)
        XCTAssertEqual(SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined(), digest)
    }
}

private final class MultipartTestProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> (Int, String))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler, let url = request.url else {
                throw URLError(.badServerResponse)
            }
            let (status, json) = try handler(request)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func body(_ request: URLRequest) throws -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        var data = Data()
        while true {
            let count = stream.read(&buffer, maxLength: 32 * 1024)
            if count == 0 { return data }
            if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}

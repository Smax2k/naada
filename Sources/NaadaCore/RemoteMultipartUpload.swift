import CryptoKit
import Foundation

/// Multipart is exclusive to the Ligerie integration. R2 assembles the
/// original bytes; the recording is never rewritten or loaded all at once.
package struct RemoteMultipartUpload {
    let session: URLSession

    package init(session: URLSession) {
        self.session = session
    }

    private struct Ticket: Decodable {
        let uploadId: String
    }

    private struct Part: Codable {
        let partNumber: Int
        let etag: String
    }

    private struct Completion: Encodable {
        let parts: [Part]
    }

    private struct Receipt: Decodable {
        let item: Item

        struct Item: Decodable {
            let id: String
        }
    }

    package func upload(
        _ recording: RemoteUploadRequest,
        totalBytes: Int64,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let file = try FileHandle(forReadingFrom: recording.fileURL)
        defer { try? file.close() }

        var digest = SHA256()
        var hashedBytes: Int64 = 0
        while let block = try file.read(upToCount: 1024 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            digest.update(data: block)
            hashedBytes += Int64(block.count)
        }
        guard hashedBytes == totalBytes else { throw RemoteUploadError.missingFile }
        try file.seek(toOffset: 0)

        let endpoint = recording.endpoint.appendingPathComponent("multipart")
        var begin = recording.urlRequest()
        begin.url = endpoint
        begin.httpMethod = "POST"
        begin.setValue(String(totalBytes), forHTTPHeaderField: "X-Naada-Size")
        begin.setValue(
            digest.finalize().map { String(format: "%02x", $0) }.joined(),
            forHTTPHeaderField: "X-Naada-Source-Id"
        )
        let (body, status) = try await request(begin, accepting: [200, 201])
        if status == 200 {
            try validateReceipt(body)
            onProgress(1)
            return
        }
        guard let ticket = try? JSONDecoder().decode(Ticket.self, from: body),
              ticket.uploadId.range(of: "\\A[A-Za-z0-9_-]{1,2048}\\z", options: .regularExpression) != nil else {
            throw RemoteUploadError.invalidResponse
        }

        let upload = endpoint.appendingPathComponent(ticket.uploadId)
        do {
            var parts: [Part] = []
            var sent: Int64 = 0
            while sent < totalBytes {
                try Task.checkCancellation()
                let partNumber = parts.count + 1
                let length = Int(min(Int64(RemoteUploadEndpoint.multipartPartBytes), totalBytes - sent))
                guard let block = try file.read(upToCount: length), block.count == length else {
                    throw RemoteUploadError.missingFile
                }
                var put = URLRequest(url: upload.appendingPathComponent(String(partNumber)))
                put.httpMethod = "PUT"
                put.timeoutInterval = recording.timeoutInterval
                put.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                put.httpBody = block
                let (response, _) = try await request(put, accepting: [200])
                guard let part = try? JSONDecoder().decode(Part.self, from: response),
                      part.partNumber == partNumber, !part.etag.isEmpty else {
                    throw RemoteUploadError.invalidResponse
                }
                parts.append(part)
                sent += Int64(length)
                onProgress(min(0.99, Double(sent) / Double(totalBytes)))
            }

            var complete = URLRequest(url: upload.appendingPathComponent("complete"))
            complete.httpMethod = "POST"
            complete.timeoutInterval = recording.timeoutInterval
            complete.setValue("application/json", forHTTPHeaderField: "Content-Type")
            complete.httpBody = try JSONEncoder().encode(Completion(parts: parts))
            let (receipt, _) = try await request(complete, accepting: [200, 201])
            try validateReceipt(receipt)
            onProgress(1)
        } catch {
            // A cancelled Task cannot make cleanup requests itself. Aborting
            // the multipart session never deletes an already committed item.
            var abort = URLRequest(url: upload, timeoutInterval: 10)
            abort.httpMethod = "DELETE"
            let cleanup = abort
            let session = self.session
            Task.detached {
                _ = try? await session.data(for: cleanup, delegate: NoRedirect())
            }
            throw error
        }
    }

    private func validateReceipt(_ data: Data) throws {
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              !receipt.item.id.isEmpty else { throw RemoteUploadError.invalidResponse }
    }

    private func request(
        _ request: URLRequest,
        accepting accepted: Set<Int>
    ) async throws -> (Data, Int) {
        let (data, reply) = try await session.data(for: request, delegate: NoRedirect())
        guard let http = reply as? HTTPURLResponse else {
            throw RemoteUploadError.invalidResponse
        }
        let status = http.statusCode
        guard accepted.contains(status) else {
            throw RemoteUploadResponse.error(forStatus: status) ?? .unexpectedStatus(status)
        }
        return (data, status)
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

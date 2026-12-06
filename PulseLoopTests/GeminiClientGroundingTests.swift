import Foundation
import XCTest
@testable import PulseLoop

private final class GeminiMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest, Data?) -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body: Data? = request.httpBody ?? request.httpBodyStream.flatMap { stream in
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            return data
        }

        let (status, responseData) = Self.handler?(request, body) ?? (500, Data())
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: responseData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class GeminiClientGroundingTests: XCTestCase {

    override func setUp() {
        super.setUp()
        GeminiClient.resetGroundingRefusedKeysForTesting()
        GeminiMockURLProtocol.handler = nil
    }

    override func tearDown() {
        GeminiMockURLProtocol.handler = nil
        GeminiClient.resetGroundingRefusedKeysForTesting()
        super.tearDown()
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GeminiMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func makeRequestData(withWebSearch: Bool) throws -> Data {
        var req: [String: Any] = [
            "model": GeminiModel.default.rawValue,
            "input": [
                ["role": "system", "content": "You are a health coach."],
                ["role": "user", "content": "What is my resting HR?"],
            ],
            "text": [
                "format": [
                    "type": "json_schema",
                    "schema": [
                        "type": "object",
                        "properties": ["summary": ["type": "string"]],
                        "required": ["summary"],
                    ],
                ],
            ],
        ]
        if withWebSearch {
            req["tools"] = [["type": "web_search"]]
        }
        return try JSONSerialization.data(withJSONObject: req)
    }

    private func successGeminiPayload(_ text: String = "{\"summary\":\"All good\"}") -> Data {
        let obj: [String: Any] = [
            "candidates": [
                [
                    "content": [
                        "role": "model",
                        "parts": [["text": text]],
                    ],
                ],
            ],
        ]
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    func testGrounding429RetriesWithoutGoogleSearchAndRemembersKey() async throws {
        var capturedBodies: [[String: Any]] = []
        GeminiMockURLProtocol.handler = { _, data in
            let json = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            capturedBodies.append(json)
            if capturedBodies.count == 1 {
                return (429, Data("{\"error\":{\"status\":\"RESOURCE_EXHAUSTED\"}}".utf8))
            }
            return (200, self.successGeminiPayload())
        }

        let client1 = GeminiClient(apiKey: "free-tier-key", session: makeSession())
        let reqData = try makeRequestData(withWebSearch: true)
        _ = try await client1.send(requestBody: reqData)

        XCTAssertEqual(capturedBodies.count, 2)
        let firstTools = capturedBodies[0]["tools"] as? [[String: Any]]
        XCTAssertNotNil(firstTools?.first?["google_search"])

        // Retry body: no google_search, JSON schema applied, skipped note appended.
        XCTAssertNil(capturedBodies[1]["tools"])
        let genConfig = capturedBodies[1]["generationConfig"] as? [String: Any]
        XCTAssertEqual(genConfig?["responseMimeType"] as? String, "application/json")
        let contentsJson = String(data: try JSONSerialization.data(withJSONObject: capturedBodies[1]["contents"] ?? []), encoding: .utf8) ?? ""
        XCTAssertTrue(contentsJson.contains("Web search was not available"))

        // Second client with the same refused key skips google_search on its first request
        // and still applies the JSON schema + skipped note.
        let client2 = GeminiClient(apiKey: "free-tier-key", session: makeSession())
        _ = try await client2.send(requestBody: reqData)
        XCTAssertEqual(capturedBodies.count, 3)
        XCTAssertNil(capturedBodies[2]["tools"])
        let cachedGenConfig = capturedBodies[2]["generationConfig"] as? [String: Any]
        XCTAssertEqual(cachedGenConfig?["responseMimeType"] as? String, "application/json")
        let cachedContentsJson = String(data: try JSONSerialization.data(withJSONObject: capturedBodies[2]["contents"] ?? []), encoding: .utf8) ?? ""
        XCTAssertTrue(cachedContentsJson.contains("Web search was not available"))
    }

    func testNonGrounding429IsNotRetried() async throws {
        var calls = 0
        GeminiMockURLProtocol.handler = { _, _ in
            calls += 1
            return (429, Data("quota exceeded".utf8))
        }

        let client = GeminiClient(apiKey: "plain-key", session: makeSession())
        let reqData = try makeRequestData(withWebSearch: false)
        do {
            _ = try await client.send(requestBody: reqData)
            XCTFail("Expected HTTP 429 error")
        } catch ResponsesError.http(let status, _) {
            XCTAssertEqual(status, 429)
        }
        XCTAssertEqual(calls, 1)
    }

    func testGrounding429FollowedByRetry429SurfacesAndDoesNotRememberKey() async throws {
        var calls = 0
        GeminiMockURLProtocol.handler = { _, _ in
            calls += 1
            return (429, Data("hard quota".utf8))
        }

        let client1 = GeminiClient(apiKey: "exhausted-key", session: makeSession())
        let reqData = try makeRequestData(withWebSearch: true)
        do {
            _ = try await client1.send(requestBody: reqData)
            XCTFail("Expected HTTP 429 error")
        } catch ResponsesError.http(let status, _) {
            XCTAssertEqual(status, 429)
        }
        XCTAssertEqual(calls, 2)

        // Key was NOT remembered because the retry also failed: a fresh client still attempts grounding.
        var thirdTools: [[String: Any]]?
        GeminiMockURLProtocol.handler = { _, data in
            let json = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            thirdTools = json["tools"] as? [[String: Any]]
            return (200, self.successGeminiPayload())
        }
        let client2 = GeminiClient(apiKey: "exhausted-key", session: makeSession())
        _ = try await client2.send(requestBody: reqData)
        XCTAssertNotNil(thirdTools?.first?["google_search"])
    }

    func testDifferentApiKeyIsUnaffectedByRefusedKey() async throws {
        var calls = 0
        GeminiMockURLProtocol.handler = { _, _ in
            calls += 1
            if calls == 1 {
                return (429, Data("refused".utf8))
            }
            return (200, self.successGeminiPayload())
        }

        let reqData = try makeRequestData(withWebSearch: true)
        let refusedClient = GeminiClient(apiKey: "key-a", session: makeSession())
        _ = try await refusedClient.send(requestBody: reqData)

        var keyBTools: [[String: Any]]?
        GeminiMockURLProtocol.handler = { _, data in
            let json = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            keyBTools = json["tools"] as? [[String: Any]]
            return (200, self.successGeminiPayload())
        }
        let otherClient = GeminiClient(apiKey: "key-b", session: makeSession())
        _ = try await otherClient.send(requestBody: reqData)
        XCTAssertNotNil(keyBTools?.first?["google_search"])
    }
}

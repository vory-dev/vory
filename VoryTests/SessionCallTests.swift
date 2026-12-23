import Foundation
import Testing
@testable import VoryCore

/// A call's task is made in the step that takes its session (`SessionCall`). Whatever happens to the session or to the
/// caller after that, the call ends once: with its answer, or as a cancelled one. And a downloaded file outlives its call.
@Suite struct SessionCallTests {
    private func request(_ server: LoopbackHTTP) throws -> URLRequest {
        URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(server.port)/api/x")))
    }

    private func makeFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("session-call-\(UUID().uuidString)", isDirectory: true)
    }

    /// A call waited for in a task of its own. It's looked at for up to five seconds and never waited for: a call that hangs hears no
    /// cancel, and a test that waited for it would hang with it.
    private final class Waiting: @unchecked Sendable {
        enum End: Equatable { case answered, failed(URLError.Code) }
        private let lock = NSLock()
        private var result: End?
        private var task: Task<Void, Never>?

        init(for call: @escaping @Sendable () async throws -> Void) {
            task = Task {
                let end: End
                do { try await call(); end = .answered } catch { end = .failed((error as? URLError)?.code ?? .unknown) }
                self.lock.withLock { self.result = end }
            }
        }

        func cancel() { task?.cancel() }

        func end() async throws -> End {
            var end: End?
            for _ in 0..<200 {
                end = lock.withLock { result }
                if end != nil { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            return try #require(end, "the call never ended")
        }
    }

    /// As a reset does that comes after the call was made and before it was started.
    @Test(arguments: [false, true]) func aSessionEndedBeforeTheStartEndsTheCall(downloading: Bool) async throws {
        let server = try LoopbackHTTP.redirector { _, _ in LoopbackHTTP.json(200, "{}") }
        defer { server.stop() }
        let session = HermesAPI.makeSession(), asked = try request(server)
        let waiting: Waiting
        if downloading {
            let call = SessionCall.download(asked, on: session, into: makeFolder())
            session.invalidateAndCancel()
            waiting = Waiting { _ = try await call.answer() }
        } else {
            let call = SessionCall.data(asked, on: session)
            session.invalidateAndCancel()
            waiting = Waiting { _ = try await call.answer() }
        }
        let end = try await waiting.end()
        #expect(end == .failed(.cancelled))
        #expect(server.count == 0)
    }

    @Test func aCallerCancelledAlreadySendsNothing() async throws {
        let server = try LoopbackHTTP.redirector { _, _ in LoopbackHTTP.json(200, "{}") }
        defer { server.stop() }
        let session = HermesAPI.makeSession()
        defer { session.invalidateAndCancel() }
        let call = SessionCall.data(try request(server), on: session)
        let end = try await Waiting {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await call.answer()
        }.end()
        #expect(end == .failed(.cancelled))
        #expect(server.count == 0)
    }

    @Test func aCancelWhileItWaitsEndsIt() async throws {
        let held = DispatchSemaphore(value: 0)
        let server = try LoopbackHTTP.redirector { _, _ in
            _ = held.wait(timeout: .now() + 10)
            return LoopbackHTTP.json(200, "{}")
        }
        defer { held.signal(); server.stop() }
        let session = HermesAPI.makeSession()
        defer { session.invalidateAndCancel() }
        let call = SessionCall.data(try request(server), on: session)
        let waiting = Waiting { _ = try await call.answer() }
        for _ in 0..<200 where server.count == 0 { try await Task.sleep(for: .milliseconds(25)) }
        try #require(server.count == 1, "NOT TESTED: the request never came")
        waiting.cancel()
        let end = try await waiting.end()
        #expect(end == .failed(.cancelled))
    }

    @Test func anAnswerComesWhole() async throws {
        let server = try LoopbackHTTP.redirector { _, _ in LoopbackHTTP.json(200, #"{"a":1}"#) }
        defer { server.stop() }
        let session = HermesAPI.makeSession()
        defer { session.invalidateAndCancel() }
        let (data, response) = try await SessionCall.data(try request(server), on: session).answer()
        #expect(String(decoding: data, as: UTF8.self) == #"{"a":1}"#)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
    }

    /// The system takes its own file away as the call ends.
    @Test func aDownloadedFileIsThereAfterTheCall() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try LoopbackHTTP.redirector { _, _ in LoopbackHTTP.json(200, #"{"a":1}"#) }
        defer { server.stop() }
        let api = HermesAPI(gateway: try RedirectCredentialTests.gateway(server), signer: RedirectCredentialTests.tokenSigner(), downloadDirectory: folder)
        let file = try await api.download("/api/file", query: [URLQueryItem(name: "path", value: "/notes/plan.json")])
        #expect(file.lastPathComponent == "plan.json")
        #expect(try String(contentsOf: file, encoding: .utf8) == #"{"a":1}"#)
        // The file in its own folder, and nothing beside that.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [file.deletingLastPathComponent().lastPathComponent])
    }

    @Test func aRefusedDownloadLeavesNothingBehind() async throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try LoopbackHTTP.redirector { _, _ in LoopbackHTTP.json(404, #"{"detail":"no such file"}"#) }
        defer { server.stop() }
        let api = HermesAPI(gateway: try RedirectCredentialTests.gateway(server), signer: RedirectCredentialTests.tokenSigner(), downloadDirectory: folder)
        let error = await #expect(throws: HermesAPIError.self) { _ = try await api.download("/api/file") }
        if case .http(404, "no such file")? = error {} else { Issue.record("\(String(describing: error))") }
        #expect(server.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}

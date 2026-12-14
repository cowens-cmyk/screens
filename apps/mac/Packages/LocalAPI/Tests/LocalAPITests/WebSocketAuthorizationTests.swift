import FlyingFox
import Foundation
import Testing

@testable import LocalAPI

@Suite(.timeLimit(.minutes(1)))
struct WebSocketAuthorizationTests {
    private func store() -> APITokenStore {
        APITokenStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("ws-tokens-\(UUID().uuidString).json"))
    }

    @Test func revokedConnectionCannotExecuteCommands() async throws {
        let tokens = store()
        let token = tokens.create(name: "Remote", scope: .control).token
        let route = APIRoute("POST", "/command", scope: .control,
                            operationId: "command", summary: "Command", tag: "Test",
                            responseSchema: .object([:])) { _ in
            Issue.record("A revoked WebSocket reached the command handler")
            return .ok
        }
        let handler = APIWebSocketHandler(router: APIRouter(routes: [route]),
                                         events: APIEventBus(), token: token, tokens: tokens)
        let (input, continuation) = AsyncStream<WSMessage>.makeStream()
        defer { continuation.finish() }
        var output = try await handler.makeMessages(for: input).makeAsyncIterator()
        #expect(await output.next() != nil) // hello confirms the session was open
        tokens.revoke(id: token.id)
        continuation.yield(.text(#"{"type":"command","method":"POST","path":"/command"}"#))
        #expect(await output.next() == nil)
    }

    @Test func revokedConnectionCannotReceiveEvents() async throws {
        let tokens = store()
        let token = tokens.create(name: "Display", scope: .view).token
        let events = APIEventBus()
        let handler = APIWebSocketHandler(router: APIRouter(routes: []),
                                         events: events, token: token, tokens: tokens)
        let (input, continuation) = AsyncStream<WSMessage>.makeStream()
        defer { continuation.finish() }
        var output = try await handler.makeMessages(for: input).makeAsyncIterator()
        #expect(await output.next() != nil)
        continuation.yield(.text(#"{"type":"subscribe","topics":["show"]}"#))
        #expect(await output.next() != nil) // subscription acknowledgement
        await events.publish(APIEvent(topic: .show, payload: Data("{}".utf8)))
        #expect(await output.next() != nil) // active tokens still receive events
        tokens.revoke(id: token.id)
        await events.publish(APIEvent(topic: .show, payload: Data("{}".utf8)))
        #expect(await output.next() == nil)
    }

    @Test func viewConnectionGetsOnlyTheLightingTopicItAskedFor() async throws {
        let tokens = store()
        let token = tokens.create(name: "Prism", scope: .view).token
        let events = APIEventBus()
        let handler = APIWebSocketHandler(router: APIRouter(routes: []),
                                         events: events, token: token, tokens: tokens)
        let (input, continuation) = AsyncStream<WSMessage>.makeStream()
        defer { continuation.finish() }
        var output = try await handler.makeMessages(for: input).makeAsyncIterator()
        #expect(await output.next() != nil)
        continuation.yield(.text(#"{"type":"subscribe","topics":["lighting"]}"#))
        guard case .text(let ack) = await output.next() else { Issue.record("No ack"); return }
        #expect(ack.contains(#""topics":["lighting"]"#))
        await events.publish(APIEvent(topic: .show, payload: Data("{}".utf8)))
        let body = #"{"positions":[{"itemId":"i","itemName":"Song","mediaId":"m","position":"song1"}],"serviceId":"s","serviceName":"Sunday"}"#
        await events.publish(APIEvent(topic: .lighting, payload: Data(body.utf8)))
        guard case .text(let frame) = await output.next() else { Issue.record("No event"); return }
        let event = try #require(JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any])
        #expect(event["type"] as? String == "event")
        #expect(event["topic"] as? String == "lighting")
        let data = try #require(event["data"] as? [String: Any])
        #expect(data["serviceId"] as? String == "s")
    }

    @Test func viewConnectionCannotRunControlCommands() async throws {
        let tokens = store()
        let token = tokens.create(name: "Display", scope: .view).token
        let route = APIRoute("POST", "/command", scope: .control,
                            operationId: "command", summary: "Command", tag: "Test",
                            responseSchema: .object([:])) { _ in
            Issue.record("A view-only WebSocket reached the command handler")
            return .ok
        }
        let handler = APIWebSocketHandler(router: APIRouter(routes: [route]),
                                         events: APIEventBus(), token: token, tokens: tokens)
        let (input, continuation) = AsyncStream<WSMessage>.makeStream()
        defer { continuation.finish() }
        var output = try await handler.makeMessages(for: input).makeAsyncIterator()
        #expect(await output.next() != nil)
        continuation.yield(.text(#"{"type":"command","method":"POST","path":"/command"}"#))
        guard case .text(let frame) = await output.next() else {
            Issue.record("Expected a scope rejection")
            return
        }
        let result = try #require(JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any])
        #expect(result["status"] as? Int == 403)
    }

    @Test(arguments: [false, true])
    func revocationDuringCommandSuppressesResponse(fails: Bool) async throws {
        let tokens = store()
        let token = tokens.create(name: "Test", scope: .view).token
        let route = APIRoute("GET", "/document", scope: .view,
                            operationId: "document", summary: "Document", tag: "Test",
                            responseSchema: .object([:])) { _ in
            tokens.revoke(id: token.id)
            if fails { throw APIError.badRequest("sensitive error detail") }
            return .raw(Data(#"{"sensitive":"content"}"#.utf8))
        }
        let handler = APIWebSocketHandler(router: APIRouter(routes: [route]),
                                         events: APIEventBus(), token: token, tokens: tokens)
        let (input, continuation) = AsyncStream<WSMessage>.makeStream()
        defer { continuation.finish() }
        var output = try await handler.makeMessages(for: input).makeAsyncIterator()
        #expect(await output.next() != nil)
        continuation.yield(.text(#"{"type":"command","method":"GET","path":"/document"}"#))
        #expect(await output.next() == nil)
    }
}

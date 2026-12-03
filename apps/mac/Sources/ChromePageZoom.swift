import Foundation
import PresenterCore

/// Zooms the page in Screens' own Chrome (a Browser slide opened from its
/// address), live, through Chrome's DevTools connection on this Mac: the
/// page is drawn at the zoom and lays out again, and the zoom holds through
/// the page's reloads. Only Screens' Chrome profile is started with the
/// connection open (127.0.0.1 only); someone's own Chrome is never touched.
@MainActor
final class ChromePageZoom {
    private let profile: URL
    private let host: String?
    private var socket: URLSessionWebSocketTask?
    private var nextID = 0
    /// A reply: whether it worked, and the script id when one was added.
    private struct Reply: Sendable {
        var identifier: String?
    }

    private var waiting: [Int: CheckedContinuation<Reply?, Never>] = [:]
    private var scriptID: String?

    init(profile: URL, url: String) {
        self.profile = profile
        host = URL(string: url)?.host
    }

    /// Sets the page's zoom; false when Chrome couldn't be reached.
    func apply(_ zoom: Double) async -> Bool {
        if socket == nil {
            guard await connect() else { return false }
            // Without it, the zoom wouldn't hold through the page's reloads.
            _ = await send("Page.enable", [:])
        }
        if let old = scriptID {
            _ = await send("Page.removeScriptToEvaluateOnNewDocument", ["identifier": old])
            scriptID = nil
        }
        let script = BrowserSlides.zoomScript(zoom)
        guard let added = await send("Page.addScriptToEvaluateOnNewDocument", ["source": script]) else {
            close()
            return false
        }
        scriptID = added.identifier
        _ = await send("Runtime.evaluate", ["expression": script])
        return true
    }

    func close() {
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        for (_, continuation) in waiting { continuation.resume(returning: nil) }
        waiting = [:]
    }

    // MARK: Connecting

    /// Chrome writes its DevTools port into the profile when it starts.
    private func connect() async -> Bool {
        for _ in 0 ..< 20 {
            if let page = await pageSocketURL() {
                let task = URLSession.shared.webSocketTask(with: page)
                task.maximumMessageSize = 16 << 20
                task.resume()
                socket = task
                receive(task)
                return true
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    private func pageSocketURL() async -> URL? {
        let file = profile.appendingPathComponent("DevToolsActivePort")
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let port = text.split(separator: "\n").first.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }),
              let list = URL(string: "http://127.0.0.1:\(port)/json/list")
        else { return nil }
        var request = URLRequest(url: list)
        request.timeoutInterval = 2
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let targets = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }
        let pages = targets.filter { ($0["type"] as? String) == "page" }
        let match = pages.first { target in
            guard let host, let url = (target["url"] as? String).flatMap(URL.init(string:)) else { return false }
            return url.host == host || (url.host ?? "").hasSuffix("." + host) || host.hasSuffix("." + (url.host ?? "-"))
        } ?? pages.first
        return (match?["webSocketDebuggerUrl"] as? String).flatMap(URL.init(string:))
    }

    // MARK: Messages

    private func send(_ method: String, _ params: [String: Any]) async -> Reply? {
        guard let socket else { return nil }
        nextID += 1
        let id = nextID
        guard let data = try? JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params]),
              let text = String(data: data, encoding: .utf8)
        else { return nil }
        return await withCheckedContinuation { continuation in
            waiting[id] = continuation
            socket.send(.string(text)) { [weak self] error in
                guard error != nil else { return }
                Task { @MainActor in self?.finish(id, nil) }
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.finish(id, nil)
            }
        }
    }

    private func finish(_ id: Int, _ result: Reply?) {
        waiting.removeValue(forKey: id)?.resume(returning: result)
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] outcome in
            // Read here, so only plain values cross to the main actor.
            var failed = false
            var replyID: Int?
            var reply: Reply?
            switch outcome {
            case .failure:
                failed = true
            case .success(let message):
                var data: Data?
                switch message {
                case .string(let text): data = text.data(using: .utf8)
                case .data(let bytes): data = bytes
                @unknown default: data = nil
                }
                if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let id = object["id"] as? Int {
                    replyID = id
                    if object["error"] == nil {
                        reply = Reply(identifier: (object["result"] as? [String: Any])?["identifier"] as? String)
                    }
                }
            }
            Task { @MainActor in
                guard let self, self.socket === task else { return }
                if failed {
                    self.close()
                    return
                }
                if let replyID { self.finish(replyID, reply) }
                self.receive(task)
            }
        }
    }
}

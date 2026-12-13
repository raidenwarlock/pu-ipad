import Foundation
import Network

/// Used when this install has no shared App Group: serves the widget data on the device's own loopback address
/// (127.0.0.1, never leaves the iPad) so the widgets can ask the running app for it.
final class WidgetServer: @unchecked Sendable {
    static let shared = WidgetServer()
    private let lock = NSLock()
    private var snap = Data()
    private var art: Data?
    private var listener: NWListener?

    func start() {
        guard !WidgetBridge.shared, listener == nil else { return }
        let p = NWParameters.tcp
        p.requiredInterfaceType = .loopback
        guard let port = NWEndpoint.Port(rawValue: WidgetBridge.port), let l = try? NWListener(using: p, on: port) else { return }
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        l.start(queue: .global(qos: .utility))
        listener = l
        NotificationCenter.default.addObserver(forName: .widgetSnapshotSaved, object: nil, queue: nil) { [weak self] n in
            if let d = n.object as? Data { self?.set(snap: d) }
        }
    }

    func set(snap d: Data) { lock.lock(); snap = d; lock.unlock() }
    func set(art d: Data?) { lock.lock(); art = d; lock.unlock() }

    private func serve(_ c: NWConnection) {
        c.start(queue: .global(qos: .utility))
        c.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self] data, _, _, _ in
            guard let self else { c.cancel(); return }
            let req = String(decoding: data ?? Data(), as: UTF8.self)
            self.lock.lock()
            let body = req.hasPrefix("GET /art") ? (self.art ?? Data()) : self.snap
            self.lock.unlock()
            let head = "HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
        }
    }
}

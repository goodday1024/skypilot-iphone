import Foundation
import Network
import UIKit
import UserNotifications
import Darwin
import idevice

/// Hosts an iOS 27 "Pair with ..." pairing request advertised over Bonjour.
///
/// The iPhone's Settings → Privacy & Security → Developer Mode page discovers the
/// `_remotepairing-pairable-host._tcp` service, connects back to our local TCP
/// listener, and drives the reversed RPPairing pair-setup. We only need Wi-Fi and
/// Local Network permission; no Mac, pairing import, VPN or tunnel is involved.
private final class OnDevicePairingSession {
    let host: OpaquePointer
    var listenFD: Int32
    let service: NetService?
    weak var manager: OnDevicePairingManager?
    private let lock = NSLock()
    private var cancelled = false

    init(host: OpaquePointer, listenFD: Int32, service: NetService?, manager: OnDevicePairingManager) {
        self.host = host
        self.listenFD = listenFD
        self.service = service
        self.manager = manager
    }

    func markCancelled() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

@MainActor
final class OnDevicePairingManager: NSObject, ObservableObject {
    static let shared = OnDevicePairingManager()

    enum Phase: Equatable {
        case idle
        case preparing
        case waiting
        case connecting
        case pin(String)
        case success
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var pin: String?
    @Published private(set) var published = false
    /// A failed pairing *try*. The same host stays advertised so Settings can retry with a new code.
    @Published private(set) var lastAttemptError: String?

    private var session: OnDevicePairingSession?
    private var service: NetService?
    private var holdsBackgroundAudio = false
    private var askedForNotifications = false

    var isActive: Bool {
        switch phase {
        case .preparing, .waiting, .connecting, .pin: return true
        default: return false
        }
    }

    private override init() {
        super.init()
    }

    func start() {
        guard !isActive else { return }
        precondition(session == nil)
        if #available(iOS 27.0, *) {
            // This Settings → Developer Mode → "Pair with …" flow exists on iOS 27+.
        } else {
            phase = .failed("本机配对需要 iOS 27 或更高版本。这个系统仍可以用「配对文件」导入。")
            return
        }
        phase = .preparing
        published = false
        pin = nil
        lastAttemptError = nil
        resetPairingLog()
        pairLog("start")
        askForNotificationPermissionIfNeeded()

        var handle: OpaquePointer?
        var serviceCString: UnsafeMutablePointer<CChar>?
        var txtData: UnsafeMutablePointer<UInt8>?
        var txtLength: UInt = 0
        let prepareError = "SkyPilot".withCString { name in
            "Mac17,7".withCString { model in
                pairable_host_prepare(name, model, false, &handle, &serviceCString,
                                      &txtData, &txtLength, nil)
            }
        }
        if let prepareError {
            let error = IdeviceBridge.consumeFFIError(prepareError, fallback: "本机配对准备失败", domain: "pairing")
            if let serviceCString { idevice_string_free(serviceCString) }
            if let txtData { idevice_data_free(txtData, txtLength) }
            phase = .failed("准备配对身份失败：\(error.localizedDescription)")
            return
        }
        guard let handle, let serviceCString, let txtData else {
            if let serviceCString { idevice_string_free(serviceCString) }
            if let txtData { idevice_data_free(txtData, txtLength) }
            phase = .failed("系统没有生成配对身份。")
            return
        }
        let serviceName = String(cString: serviceCString)
        idevice_string_free(serviceCString)
        pairLog("prepared host identity")
        let txt = Data(bytes: txtData, count: Int(txtLength))
        idevice_data_free(txtData, txtLength)

        guard let txtDictionary = Self.pairingTXTRecords(from: txt) else {
            pairable_host_free(handle)
            phase = .failed("无法编码配对广播信息（TXT）。")
            return
        }

        let fd = Self.makeListenSocket()
        guard fd >= 0 else {
            pairable_host_free(handle)
            phase = .failed("无法打开本地配对端口。请确认 Wi-Fi 已连接。")
            return
        }
        guard let port = Self.listeningPort(of: fd) else {
            close(fd)
            pairable_host_free(handle)
            phase = .failed("无法读取本地配对端口。")
            return
        }

        let service = NetService(domain: "local.", type: "_remotepairing-pairable-host._tcp.",
                                 name: serviceName, port: Int32(port))
        service.delegate = self
        service.schedule(in: .main, forMode: .common)
        if !service.setTXTRecord(Self.dnsTXTData(from: txtDictionary)) {
            close(fd)
            pairable_host_free(handle)
            phase = .failed("无法设置配对广播信息。")
            return
        }
        service.publish()
        pairLog("publishing service on port \(port)")

        let session = OnDevicePairingSession(host: handle, listenFD: fd, service: service, manager: self)
        self.session = session
        self.service = service

        // Keep the app alive while the owner is in Settings. The silent audio keepalive
        // uses the existing audio background mode; it is independent of the screen tunnel.
        BackgroundAudioManager.shared.requestStart()
        holdsBackgroundAudio = true

        phase = .waiting
        Task.detached(priority: .userInitiated) {
            Self.acceptLoop(session)
        }
    }

    /// Cancels an unfinished pairing attempt. A completed pairing file is left untouched.
    func cancel() {
        guard let session else {
            if phase == .preparing || phase == .waiting || phase == .connecting {
                phase = .idle
            }
            return
        }
        session.markCancelled()
        self.session = nil
        service?.stop()
        service = nil
        closeListener(session)
        finishAudio()
        phase = .idle
        pin = nil
        published = false
        lastAttemptError = nil
        pairLog("cancelled")
        // Do not free `host` here: the accept-loop worker owns it and frees it after it exits.
        _ = session
    }

    private func finishAudio() {
        if holdsBackgroundAudio {
            holdsBackgroundAudio = false
            BackgroundAudioManager.shared.requestStop()
        }
    }

    private func closeListener(_ session: OnDevicePairingSession) {
        let fd = session.listenFD
        guard fd >= 0 else { return }
        shutdown(fd, SHUT_RDWR)
        close(fd)
        // Sessions only mutate listenFD on the main actor; set the shared box to -1.
        session.listenFD = -1
    }

    // MARK: - Called from worker / NetService

    fileprivate func connectionAccepted(_ session: OnDevicePairingSession) {
        guard session === self.session else { return }
        lastAttemptError = nil
        phase = .connecting
        pairLog("connection accepted")
        // Keep advertising and listening: Settings keeps the same "Pair with SkyPilot" entry for
        // its retry and, importantly, may treat withdrawing the Bonjour service as an aborted
        // configuration ("配置被打断"). Advertising ends only on success / cancel / failure.
    }

    fileprivate func receivedPIN(_ session: OnDevicePairingSession, _ code: String) {
        guard session === self.session else { return }
        lastAttemptError = nil
        pin = code
        phase = .pin(code)
        pairLog("PIN requested")
        postPINNotification(code)
    }

    /// One pair-setup attempt (wrong PIN, connection dropped, …) failed. The phone normally asks
    /// for a new code and reconnects; keep the same host identity advertised and accept again.
    fileprivate func pairingAttemptFailed(_ session: OnDevicePairingSession, _ message: String) {
        guard session === self.session else { return }
        pin = nil
        lastAttemptError = message
        phase = .waiting
        pairLog("attempt failed: \(message)")
    }

    fileprivate func pairingSucceeded(_ session: OnDevicePairingSession, pairingFile: OpaquePointer?) {
        guard session === self.session else {
            if let pairingFile { rp_pairing_file_free(pairingFile) }
            return
        }
        guard let pairingFile else {
            stopSession(session)
            phase = .failed("系统没有返回配对文件，请重试。")
            return
        }
        defer { rp_pairing_file_free(pairingFile) }
        do {
            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent("skydive-ondevice-\(UUID().uuidString).plist")
            defer { try? FileManager.default.removeItem(at: temporary) }
            let writeError = temporary.path.withCString { rp_pairing_file_write(pairingFile, $0) }
            if let writeError {
                let error = IdeviceBridge.consumeFFIError(writeError, fallback: "保存配对文件失败", domain: "pairing")
                throw error
            }
            try PairingFileStore.replace(with: temporary)
            stopSession(session)
            phase = .success
            pairLog("success; pairing file saved")
            Task { await Connection.shared.connect(userInitiated: true) }
        } catch {
            stopSession(session)
            phase = .failed("保存配对文件失败：\(error.localizedDescription)")
        }
    }

    /// The accept loop ended without completing pairing (the listener closed unexpectedly).
    fileprivate func acceptLoopStopped(_ session: OnDevicePairingSession, _ message: String) {
        guard session === self.session else { return }
        stopSession(session)
        phase = .failed("配对服务已停止：\(message)。请重试。")
        pairLog("accept loop stopped: \(message)")
    }

    /// Terminal cleanup for a whole pairing attempt. The accept-loop worker still frees the host
    /// after its loop exits; never free it here.
    private func stopSession(_ session: OnDevicePairingSession) {
        session.markCancelled()
        if session.listenFD >= 0 { closeListener(session) }
        session.service?.stop()
        if self.session === session {
            self.session = nil
            service = nil
            finishAudio()
            pin = nil
            published = false
        }
    }

    // MARK: - Diagnostics

    /// Small, secret-free trace in Library/Caches so a report can be pulled from the device
    /// without needing a live syslog stream. Pairing codes and keys are never logged.
    private var pairingLogURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ondevice-pairing.log")
    }

    private func resetPairingLog() {
        try? FileManager.default.removeItem(at: pairingLogURL)
    }

    private func pairLog(_ message: String) {
        let line = "\(Date().ISO8601Format()) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: pairingLogURL.path),
           let handle = try? FileHandle(forWritingTo: pairingLogURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: pairingLogURL)
        }
    }

    // MARK: - Notification

    private func askForNotificationPermissionIfNeeded() {
        guard !askedForNotifications else { return }
        askedForNotifications = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func postPINNotification(_ code: String) {
        let content = UNMutableNotificationContent()
        content.title = "SkyPilot 配对码"
        content.body = "在系统设置里输入：\(code)"
        content.sound = .default
        content.threadIdentifier = "skydive-pairing"
        let request = UNNotificationRequest(
            identifier: "skydive-pairing-pin",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false)
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Networking

    private nonisolated static func makeListenSocket() -> Int32 {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var dontV6Only: Int32 = 0
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &dontV6Only, socklen_t(MemoryLayout<Int32>.size))
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = 0
        addr.sin6_addr = in6addr_any
        let bindResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        guard bindResult == 0, listen(fd, 8) == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    private nonisolated static func listeningPort(of fd: Int32) -> UInt16? {
        var addr = sockaddr_in6()
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let result = withUnsafeMutablePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getsockname(fd, sockaddrPointer, &length)
            }
        }
        guard result == 0 else { return nil }
        return UInt16(bigEndian: addr.sin6_port)
    }

    private nonisolated static func acceptLoop(_ session: OnDevicePairingSession) {
        defer { pairable_host_free(session.host) }

        while !session.isCancelled {
            let listenFD = session.listenFD
            guard listenFD >= 0 else { break }

            var addr = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let clientFD = withUnsafeMutablePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    accept(listenFD, sockaddrPointer, &length)
                }
            }
            guard clientFD >= 0 else {
                if errno == EINTR { continue }
                let message = String(cString: strerror(errno))
                if !session.isCancelled {
                    Task { @MainActor [weak manager = session.manager] in
                        manager?.acceptLoopStopped(session, message)
                    }
                }
                break
            }

            Task { @MainActor [weak manager = session.manager] in
                manager?.connectionAccepted(session)
            }

            var pairingFile: OpaquePointer?
            let error = pairable_host_accept_fd(
                session.host, clientFD, onDevicePairingPINCallback,
                Unmanaged.passUnretained(session).toOpaque(), nil, &pairingFile
            )
            close(clientFD)

            if let error {
                let nsError = IdeviceBridge.consumeFFIError(error, fallback: "配对握手失败", domain: "pairing")
                Task { @MainActor [weak manager = session.manager] in
                    manager?.pairingAttemptFailed(session, nsError.localizedDescription)
                }
                // A wrong PIN / dropped connection leaves the host advertised. The phone will
                // ask for a fresh code, and reconnect to this very TCP listener.
                continue
            }

            Task { @MainActor [weak manager = session.manager] in
                manager?.pairingSucceeded(session, pairingFile: pairingFile)
            }
            break
        }
    }

    // MARK: - TXT records

    private nonisolated static func pairingTXTRecords(from data: Data) -> [String: String]? {
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = object as? [String: Any] else { return nil }
        var result: [String: String] = [:]
        for (key, value) in dictionary {
            result[key] = value as? String ?? "\(value)"
        }
        return result
    }

    /// DNS-SD TXT wire format: one or more length-prefixed "key=value" strings.
    private nonisolated static func dnsTXTData(from records: [String: String]) -> Data {
        var result = Data()
        for (key, value) in records {
            let entry = Data((key + "=" + value).utf8)
            guard entry.count <= 255 else { continue }
            result.append(UInt8(entry.count))
            result.append(entry)
        }
        return result
    }
}

/// C callback invoked by the Rust pairing host from a worker thread. The context is the
/// retained OnDevicePairingSession passed to `pairable_host_accept_fd`.
private let onDevicePairingPINCallback: PairableHostPinCb = { pin, context in
    guard let pin, let context else { return }
    let code = String(cString: pin)
    let session = Unmanaged<OnDevicePairingSession>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor [weak manager = session.manager] in
        manager?.receivedPIN(session, code)
    }
}

extension OnDevicePairingManager: NetServiceDelegate {
    func netServiceDidPublish(_ sender: NetService) {
        published = true
        pairLog("didPublish")
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        guard let session else { return }
        let code = errorDict[NetService.errorCode]?.intValue ?? 0
        pairLog("didNotPublish code=\(code)")
        stopSession(session)
        phase = .failed("无法广播配对服务（错误 \(code)）。请确认 Wi-Fi 已连接，并在 设置 → 隐私与安全性 → 本地网络 允许 SkyPilot。")
    }
}

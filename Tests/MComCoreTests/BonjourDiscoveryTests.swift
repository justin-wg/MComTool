import XCTest
import dnssd
@testable import MComCore

final class BonjourDiscoveryTests: XCTestCase {
    func testLocalServiceDiscoveryResolutionAndStopLifecycle() throws {
        let serviceName = "MComTool-test-\(UUID().uuidString)"
        let marker = UUID().uuidString
        let expectedPort = UInt16.random(in: 20_000...60_000)
        let terminal = expectation(description: "local Bonjour service resolved or an explicit error returned")
        let stopPublished = expectation(description: "stop published its final inactive snapshot")
        let observation = BonjourTestObservation(terminal: terminal, stopPublished: stopPublished, serviceName: serviceName)
        let discovery = BonjourDiscovery()
        discovery.onServices = { observation.services($0) }
        discovery.onStatus = { observation.status($0) }
        let registration = BonjourTestRegistration { observation.registrationResult($0) }
        defer {
            if !observation.snapshot().stopped { discovery.stop() }
            registration.stop()
        }

        var txt = Data()
        for entry in ["marker=\(marker)", "note=本机集成测试", "flag"] {
            let bytes = Data(entry.utf8)
            txt.append(UInt8(bytes.count)); txt.append(bytes)
        }
        let registrationStatus = registration.start(name: serviceName, port: expectedPort, txt: txt)
        if registrationStatus == kDNSServiceErr_PolicyDenied {
            throw XCTSkip("macOS 本地网络策略明确拒绝 DNSServiceRegister（PolicyDenied，-65570）；此环境未授予测试进程本地网络访问权限。")
        }
        guard registrationStatus == kDNSServiceErr_NoError else {
            XCTFail("DNSServiceRegister / dispatch scheduling failed: \(registrationStatus)")
            return
        }
        try discovery.start(types: ["_mcomtool._tcp"], domain: "local.")
        let resolutionWait = XCTWaiter.wait(for: [terminal], timeout: 10)
        let resolved = observation.snapshot()
        if resolved.policyDenied {
            throw XCTSkip("macOS 本地网络策略明确拒绝 Bonjour 注册或发现（PolicyDenied，-65570）；\(resolved.statuses.joined(separator: " | "))")
        }
        guard resolutionWait == .completed else {
            XCTFail("本机 Bonjour 集成测试超时；不是已确认的 PolicyDenied，因此不能跳过。状态：\(resolved.statuses.joined(separator: " | "))")
            return
        }
        guard resolved.registrationError == nil else {
            XCTFail("DNSServiceRegister callback failed: \(resolved.registrationError ?? 0)")
            return
        }
        let service = try XCTUnwrap(resolved.resolved, "未收到已解析服务；\(resolved.statuses.joined(separator: " | "))")
        XCTAssertEqual(service.name, serviceName)
        XCTAssertEqual(service.type.trimmingCharacters(in: CharacterSet(charactersIn: ".")), "_mcomtool._tcp")
        XCTAssertEqual(service.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")), "local")
        XCTAssertFalse(service.host.isEmpty, "SRV 主机名必须解析成功")
        XCTAssertEqual(service.port, expectedPort, "DNS-SD 网络字节序端口必须被正确转换")
        XCTAssertFalse(service.addresses.isEmpty, "地址查询必须成功：\(service.error ?? "无错误详情")")
        XCTAssertNil(service.error)
        XCTAssertEqual(service.txt["marker"], marker)
        XCTAssertEqual(service.txt["note"], "本机集成测试")
        XCTAssertEqual(service.txt["flag"], "")

        discovery.stop()
        XCTAssertEqual(XCTWaiter.wait(for: [stopPublished], timeout: 1), .completed)
        let stopped = observation.snapshot()
        XCTAssertTrue(stopped.stopped)
        XCTAssertTrue(stopped.finalServices.allSatisfy { !$0.resolving })
        XCTAssertEqual(stopped.finalServices.first { $0.name == serviceName }?.port, expectedPort)

        // Withdrawing the registration causes a real browse change. A stopped browser must not
        // allow that event, or a pending resolver completion, to overwrite its final snapshot.
        registration.stop()
        let quietPeriod = expectation(description: "observe post-stop callbacks")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.75) { quietPeriod.fulfill() }
        XCTAssertEqual(XCTWaiter.wait(for: [quietPeriod], timeout: 1), .completed)
        let afterStop = observation.snapshot()
        XCTAssertEqual(afterStop.servicesAfterFinalStop, 0, "停止后的异步回调覆盖了最终服务快照")
        XCTAssertTrue(afterStop.statusesAfterStop.isEmpty, "停止后的浏览/解析回调仍在改变状态：\(afterStop.statusesAfterStop)")
    }
}

private final class BonjourTestObservation {
    struct Snapshot {
        var resolved: BonjourService?
        var registrationError: DNSServiceErrorType?
        var statuses: [String] = []
        var policyDenied = false
        var stopped = false
        var finalServices: [BonjourService] = []
        var servicesAfterFinalStop = 0
        var statusesAfterStop: [String] = []
    }
    private let lock = NSLock()
    private let terminal: XCTestExpectation
    private let stopPublished: XCTestExpectation
    private let serviceName: String
    private var state = Snapshot()
    private var terminalFulfilled = false
    private var stopFulfilled = false
    init(terminal: XCTestExpectation, stopPublished: XCTestExpectation, serviceName: String) {
        self.terminal = terminal; self.stopPublished = stopPublished; self.serviceName = serviceName
    }
    private func completeOnce() {
        guard !terminalFulfilled else { return }
        terminalFulfilled = true; terminal.fulfill()
    }
    func registrationResult(_ error: DNSServiceErrorType) {
        lock.lock(); defer { lock.unlock() }
        guard error != kDNSServiceErr_NoError else { return }
        state.registrationError = error
        if error == kDNSServiceErr_PolicyDenied { state.policyDenied = true }
        completeOnce()
    }
    func status(_ status: String) {
        lock.lock(); defer { lock.unlock() }
        state.statuses.append(status)
        if status == "已停止发现" { state.stopped = true; return }
        if state.stopped { state.statusesAfterStop.append(status) }
        // This recognizes only the explicit DNS-SD policy code/name; timeouts, NoAuth,
        // generic permission hints and unrelated failures remain real test failures.
        if status.contains("PolicyDenied") || status.contains("-65570") {
            state.policyDenied = true; completeOnce()
        }
    }
    func services(_ services: [BonjourService]) {
        lock.lock(); defer { lock.unlock() }
        if state.stopped {
            if !stopFulfilled {
                state.finalServices = services; stopFulfilled = true; stopPublished.fulfill()
            } else { state.servicesAfterFinalStop += 1 }
            return
        }
        if let service = services.first(where: { $0.name == serviceName && !$0.resolving }) {
            state.resolved = service; completeOnce()
        }
    }
    func snapshot() -> Snapshot { lock.lock(); defer { lock.unlock() }; return state }
}

private final class BonjourTestRegistration {
    private let queue = DispatchQueue(label: "MComTool.tests.bonjour-registration")
    private var reference: DNSServiceRef?
    private let onResult: (DNSServiceErrorType) -> Void
    init(onResult: @escaping (DNSServiceErrorType) -> Void) { self.onResult = onResult }
    func start(name: String, port: UInt16, txt: Data) -> DNSServiceErrorType {
        queue.sync {
            // A nil host registers this Mac's normal .local hostname and its A/AAAA records.
            // No remote device or server connection is involved in this discovery-only test.
            let result = txt.withUnsafeBytes { bytes in
                DNSServiceRegister(&reference, UInt32(kDNSServiceFlagsNoAutoRename), 0, name, "_mcomtool._tcp", "local.", nil, port.bigEndian, UInt16(txt.count), bytes.baseAddress, { _, _, error, _, _, _, context in
                    guard let context else { return }
                    Unmanaged<BonjourTestRegistration>.fromOpaque(context).takeUnretainedValue().onResult(error)
                }, Unmanaged.passUnretained(self).toOpaque())
            }
            guard result == kDNSServiceErr_NoError, let reference else { return result }
            let scheduled = DNSServiceSetDispatchQueue(reference, queue)
            if scheduled != kDNSServiceErr_NoError { DNSServiceRefDeallocate(reference); self.reference = nil }
            return scheduled
        }
    }
    func stop() {
        queue.sync {
            if let reference { DNSServiceRefDeallocate(reference); self.reference = nil }
        }
    }
    deinit { stop() }
}

import Foundation
import Darwin

public struct SerialConfiguration {
    public var path: String, baud: Int, dataBits: Int, stopBits: Int, parity: String, flow: String
    public var dtr: Bool, rts: Bool
    public init(path: String, baud: Int = 9600, dataBits: Int = 8, stopBits: Int = 1, parity: String = "None", flow: String = "None", dtr: Bool = true, rts: Bool = true) {
        self.path = path; self.baud = baud; self.dataBits = dataBits; self.stopBits = stopBits; self.parity = parity; self.flow = flow; self.dtr = dtr; self.rts = rts
    }
}

public final class SerialTransport: Transport {
    public var onState: ((ConnectionState) -> Void)?
    public var onReceive: ((Data, String) -> Void)?
    public var onSent: ((Data, String) -> Void)?
    public var onError: ((String) -> Void)?
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var writeActive = false
    private var original = termios()
    private var path = ""
    private var pending: [(Data, Int)] = []
    private var pendingBytes = 0
    public init() {}
    public static func ports() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []).filter { $0.hasPrefix("cu.") }.sorted().map { "/dev/\($0)" } }
    public func open(_ config: SerialConfiguration) {
        close(); onState?(.connecting)
        guard config.baud > 0, (5...8).contains(config.dataBits), (1...2).contains(config.stopBits) else { onState?(.failed("串口参数不正确")); return }
        let descriptor = Darwin.open(config.path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard descriptor >= 0 else { onState?(.failed(Self.systemError())); return }
        fd = descriptor; path = config.path
        guard tcgetattr(fd, &original) == 0 else { fail(Self.systemError()); return }
        var options = original; cfmakeraw(&options)
        options.c_cflag &= ~tcflag_t(CSIZE | PARENB | PARODD | CSTOPB | CRTSCTS)
        let sizes = [5: CS5, 6: CS6, 7: CS7, 8: CS8]
        options.c_cflag |= tcflag_t(sizes[config.dataBits]! | CLOCAL | CREAD)
        if config.stopBits == 2 { options.c_cflag |= tcflag_t(CSTOPB) }
        if config.parity != "None" { options.c_cflag |= tcflag_t(PARENB); if config.parity == "Odd" { options.c_cflag |= tcflag_t(PARODD) }; options.c_iflag |= tcflag_t(INPCK) }
        if config.flow == "RTS/CTS" { options.c_cflag |= tcflag_t(CRTSCTS) }
        if config.flow == "XON/XOFF" { options.c_iflag |= tcflag_t(IXON | IXOFF) }
        withUnsafeMutableBytes(of: &options.c_cc) { $0[Int(VMIN)] = 1; $0[Int(VTIME)] = 0 }
        let standardRates: Set<Int> = [50, 75, 110, 134, 150, 200, 300, 600, 1200, 1800, 2400, 4800, 9600, 19200, 38400, 57600, 115200, 230400]
        let speed = speed_t(standardRates.contains(config.baud) ? config.baud : 9600)
        cfsetispeed(&options, speed); cfsetospeed(&options, speed)
        guard tcsetattr(fd, TCSANOW, &options) == 0 else { fail(Self.systemError()); return }
        if !standardRates.contains(config.baud) {
            var customSpeed = speed_t(config.baud)
            // IOSSIOSPEED = _IOW('T', 2, speed_t), from Apple's IOSerialFamily/ioss.h.
            guard ioctl(fd, 0x80085402, &customSpeed) == 0 else { fail("设备不支持此波特率：\(Self.systemError())"); return }
        }
        _ = tcflush(fd, TCIOFLUSH)
        setLines(dtr: config.dtr, rts: config.rts, reportErrors: false)
        let read = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        read.setEventHandler { [weak self] in self?.readBytes() }
        // Closing in the cancel handler prevents fd reuse while a dispatch source is still alive.
        read.setCancelHandler { Darwin.close(descriptor) }; source = read; read.resume()
        let writer = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
        writer.setEventHandler { [weak self] in self?.drain() }; writeSource = writer
        onState?(.connected)
    }
    public func setLines(dtr: Bool, rts: Bool, reportErrors: Bool = true) {
        guard fd >= 0 else { return }
        var set: Int32 = (dtr ? TIOCM_DTR : 0) | (rts ? TIOCM_RTS : 0)
        var clear: Int32 = (dtr ? 0 : TIOCM_DTR) | (rts ? 0 : TIOCM_RTS)
        if ioctl(fd, TIOCMBIS, &set) != 0 || ioctl(fd, TIOCMBIC, &clear) != 0 { if reportErrors { onError?("控制线设置失败：\(Self.systemError())") } }
    }
    public func send(_ data: Data, to peer: String? = nil) {
        guard fd >= 0 else { onError?("串口尚未打开"); return }
        guard pendingBytes + data.count <= 4 * 1024 * 1024 else { onError?("串口发送队列已满，请降低发送频率"); return }
        pending.append((data, 0)); pendingBytes += data.count
        if !writeActive { writeActive = true; writeSource?.resume() }; drain()
    }
    private func drain() {
        guard fd >= 0 else { return }
        while !pending.isEmpty {
            let (data, offset) = pending[0]
            let count = data.withUnsafeBytes { bytes in Darwin.write(fd, bytes.baseAddress?.advanced(by: offset), data.count - offset) }
            if count < 0 { if errno == EAGAIN || errno == EWOULDBLOCK { return }; if errno == EINTR { continue }; fail(Self.systemError()); return }
            if count == 0 && !data.isEmpty { return }
            pendingBytes -= count
            if offset + count == data.count { pending.removeFirst(); onSent?(data, path) } else { pending[0].1 += count }
        }
        if writeActive { writeActive = false; writeSource?.suspend() }
    }
    private func readBytes() {
        guard fd >= 0 else { return }
        var bytes = [UInt8](repeating: 0, count: 65536)
        for _ in 0..<64 {
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count > 0 { onReceive?(Data(bytes.prefix(count)), path) }
            else if count == 0 { fail("串口设备已断开"); return }
            else { if errno == EINTR { continue }; if errno != EAGAIN && errno != EWOULDBLOCK { fail(Self.systemError()) }; return }
        }
    }
    private func fail(_ message: String) { close(); onState?(.failed(message)) }
    public func close() {
        if let writer = writeSource { if !writeActive { writer.resume() }; writer.cancel(); writeSource = nil }; writeActive = false
        if fd >= 0 { _ = tcsetattr(fd, TCSANOW, &original); if let source { source.cancel(); self.source = nil } else { Darwin.close(fd) }; fd = -1 }
        pending.removeAll(); pendingBytes = 0; onState?(.idle)
    }
    deinit { if let writer = writeSource { if !writeActive { writer.resume() }; writer.cancel() }; if let source { source.cancel() } else if fd >= 0 { Darwin.close(fd) } }
    private static func systemError() -> String { String(cString: strerror(errno)) }
}

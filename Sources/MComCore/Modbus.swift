import Foundation

public enum ModbusFunction: UInt8, CaseIterable, Codable, Identifiable {
    case readCoils = 1, readDiscreteInputs = 2, readHolding = 3, readInput = 4, writeCoil = 5, writeRegister = 6, writeCoils = 15, writeRegisters = 16
    public var id: UInt8 { rawValue }
    public var title: String {
        switch self {
        case .readCoils: return "01 · 读线圈"; case .readDiscreteInputs: return "02 · 读离散输入"
        case .readHolding: return "03 · 读保持寄存器"; case .readInput: return "04 · 读输入寄存器"
        case .writeCoil: return "05 · 写单线圈"; case .writeRegister: return "06 · 写单寄存器"
        case .writeCoils: return "0F · 写多线圈"; case .writeRegisters: return "10 · 写多寄存器"
        }
    }
    public var isRead: Bool { rawValue <= 4 }
    public var isBit: Bool { self == .readCoils || self == .readDiscreteInputs || self == .writeCoil || self == .writeCoils }
}

public struct ModbusRequest: Equatable {
    public let unit: UInt8
    public let function: ModbusFunction
    public let address: UInt16
    public let quantity: UInt16
    public let values: [UInt16]
    public init(unit: UInt8, function: ModbusFunction, address: UInt16, quantity: UInt16 = 1, values: [UInt16] = []) {
        self.unit = unit; self.function = function; self.address = address; self.quantity = quantity; self.values = values
    }
    public func frame() throws -> Data {
        guard unit <= 247, !(unit == 0 && function.isRead) else { throw ToolError.invalid("从站地址为 1…247；地址 0 只允许广播写入") }
        var data = Data([unit, function.rawValue]); data.appendBE(address)
        let limit: UInt16 = function.isBit ? (function.isRead ? 2000 : 1968) : (function.isRead ? 125 : 123)
        if function.isRead || function == .writeRegisters || function == .writeCoils {
            guard quantity > 0, quantity <= limit, UInt32(address) + UInt32(quantity) <= 65536 else { throw ToolError.invalid("数量或地址超出协议范围（数量 1…\(limit)）") }
        }
        switch function {
        case .readCoils, .readDiscreteInputs, .readHolding, .readInput: data.appendBE(quantity)
        case .writeCoil:
            guard let value = values.first, values.count == 1, value <= 1 else { throw ToolError.invalid("线圈值必须为 0 或 1") }
            data.appendBE(value == 0 ? 0 : 0xff00)
        case .writeRegister:
            guard values.count == 1 else { throw ToolError.invalid("请输入一个寄存器值") }; data.appendBE(values[0])
        case .writeRegisters:
            guard values.count == Int(quantity) else { throw ToolError.invalid("寄存器值个数必须与数量一致") }
            data.appendBE(quantity); data.append(UInt8(quantity * 2)); values.forEach { data.appendBE($0) }
        case .writeCoils:
            guard values.count == Int(quantity), values.allSatisfy({ $0 <= 1 }) else { throw ToolError.invalid("线圈值个数必须与数量一致，值为 0 或 1") }
            data.appendBE(quantity); data.append(UInt8((quantity + 7) / 8))
            var bits = [UInt8](repeating: 0, count: Int((quantity + 7) / 8))
            for (index, value) in values.enumerated() where value == 1 { bits[index / 8] |= 1 << (index % 8) }; data.append(contentsOf: bits)
        }
        return ModbusCRC.append(to: data)
    }
    public func parseResponse(_ frame: Data) throws -> [UInt16] {
        guard frame.count >= 5, ModbusCRC.valid(frame), frame[0] == unit else { throw ToolError.invalid("Modbus 响应地址或 CRC 不匹配") }
        if frame[1] == function.rawValue | 0x80 { throw ToolError.invalid("Modbus 异常 \(String(format: "%02X", frame[2]))：\(Self.exceptionText(frame[2]))") }
        guard frame[1] == function.rawValue else { throw ToolError.invalid("Modbus 功能码不匹配") }
        if function.isRead {
            let byteCount = function.isBit ? Int((quantity + 7) / 8) : Int(quantity) * 2
            guard frame.count == byteCount + 5, Int(frame[2]) == byteCount else { throw ToolError.invalid("Modbus 响应长度与请求数量不一致") }
            if function.isBit { return (0..<Int(quantity)).map { UInt16((frame[3 + $0 / 8] >> ($0 % 8)) & 1) } }
            return (0..<Int(quantity)).map { frame.uint16BE(at: 3 + $0 * 2) }
        }
        let request = try self.frame()
        guard frame.count == 8, frame.prefix(6) == request.prefix(6) else { throw ToolError.invalid("Modbus 写入确认内容不匹配") }
        return values
    }
    public static func exceptionText(_ code: UInt8) -> String {
        switch code { case 1: return "非法功能"; case 2: return "非法数据地址"; case 3: return "非法数据值"; case 4: return "设备故障"; case 5: return "已确认，处理中"; case 6: return "设备忙"; case 10: return "网关路径不可用"; case 11: return "目标设备无响应"; default: return "未知异常" }
    }
}

public enum ModbusCRC {
    public static func checksum(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0xffff
        for byte in data { crc ^= UInt16(byte); for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xa001 : crc >> 1 } }
        return crc
    }
    public static func append(to data: Data) -> Data { var frame = data; let crc = checksum(data); frame.append(UInt8(crc & 0xff)); frame.append(UInt8(crc >> 8)); return frame }
    public static func valid(_ data: Data) -> Bool { data.count >= 4 && checksum(data) == 0 }
}

/// Extracts CRC-valid response frames from arbitrary serial chunks, including fragmented and coalesced frames.
public struct ModbusResponseDecoder {
    private var buffer = Data()
    public init() {}
    public mutating func reset() { buffer.removeAll(keepingCapacity: true) }
    public mutating func feed(_ data: Data) -> [Data] {
        buffer.append(data); if buffer.count > 4096 { buffer = Data(buffer.suffix(512)) }
        var frames: [Data] = []
        // Search all offsets so a noisy prefix with a plausible length cannot stall a complete response.
        while buffer.count >= 5 {
            var match: (Int, Int)?
            for start in 0...(buffer.count - 5) {
                let function = buffer[start + 1]; let length: Int
                if function & 0x80 != 0 { length = 5 }
                else if (1...4).contains(function) { length = Int(buffer[start + 2]) + 5 }
                else if [5, 6, 15, 16].contains(function) { length = 8 }
                else { continue }
                guard length <= 256, start + length <= buffer.count else { continue }
                if ModbusCRC.valid(Data(buffer[start..<(start + length)])) { match = (start, length); break }
            }
            guard let (offset, count) = match else { break }
            frames.append(Data(buffer[offset..<(offset + count)])); buffer = Data(buffer.dropFirst(offset + count))
        }
        return frames
    }
}

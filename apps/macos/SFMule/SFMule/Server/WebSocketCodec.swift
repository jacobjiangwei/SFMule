import CryptoKit
import Foundation

nonisolated enum WebSocketOpcode: UInt8, Sendable {
    case text = 0x1
    case close = 0x8
    case ping = 0x9
    case pong = 0xA
}

nonisolated struct WebSocketFrame: Sendable {
    let opcode: UInt8
    let payload: Data
}

nonisolated enum WebSocketCodec {
    private static let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    static func acceptKey(for clientKey: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((clientKey.trimmingCharacters(in: .whitespacesAndNewlines) + guid).utf8))
        return Data(digest).base64EncodedString()
    }

    static func encodeFrame(opcode: WebSocketOpcode, payload: Data) -> Data {
        var frame = Data([0x80 | opcode.rawValue])
        let len = payload.count
        if len < 126 {
            frame.append(UInt8(len))
        } else if len <= 65535 {
            frame.append(126)
            frame.append(UInt8((len >> 8) & 0xFF))
            frame.append(UInt8(len & 0xFF))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(len) >> UInt64(shift)) & 0xFF))
            }
        }
        frame.append(payload)
        return frame
    }

    static func encodeText(_ text: String) -> Data {
        encodeFrame(opcode: .text, payload: Data(text.utf8))
    }

    static func decodeNextFrame(from buffer: inout Data) -> WebSocketFrame? {
        guard buffer.count >= 2 else { return nil }
        let bytes = [UInt8](buffer)
        let opcode = bytes[0] & 0x0F
        let masked = (bytes[1] & 0x80) != 0
        var length = Int(bytes[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard bytes.count >= offset + 2 else { return nil }
            length = (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
            offset += 2
        } else if length == 127 {
            guard bytes.count >= offset + 8 else { return nil }
            var full: UInt64 = 0
            for i in 0..<8 { full = (full << 8) | UInt64(bytes[offset + i]) }
            length = Int(min(full, UInt64(Int.max)))
            offset += 8
        }
        let maskLen = masked ? 4 : 0
        guard bytes.count >= offset + maskLen + length else { return nil }
        var payload = Data(bytes[(offset + maskLen)..<(offset + maskLen + length)])
        if masked {
            let mask = Array(bytes[offset..<(offset + 4)])
            for i in 0..<payload.count { payload[i] ^= mask[i % 4] }
        }
        buffer.removeFirst(offset + maskLen + length)
        return WebSocketFrame(opcode: opcode, payload: payload)
    }
}

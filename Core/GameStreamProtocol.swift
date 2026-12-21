import Foundation
import os

/// OPADSTREAM v1 (`OPS1`) wire protocol — 100% MIT, big-endian network byte order, pure Foundation.
/// Matches the companion `opad-stream` Linux host binary byte-for-byte.
enum OPS1 {
    static let magic: [UInt8] = [0x4F, 0x50, 0x53, 0x31] // "OPS1"
    static let videoHeaderSize = 28
    static let audioHeaderSize = 24
    static let controlHeaderSize = 16
    static let defaultPort: UInt16 = 8495
    static let defaultAudioSampleRate = 48_000
    static let defaultAudioChannels = 2
    static let defaultAudioFramesPerPacket: UInt16 = 240 // 5 ms @ 48 kHz (960 bytes PCM16 LE stereo)

    enum Codec: String, Codable, Equatable, Sendable {
        case hevc
        case h264

        var packetKind: UInt8 {
            switch self {
            case .hevc: return PacketKind.videoHEVC.rawValue
            case .h264: return PacketKind.videoH264.rawValue
            }
        }

        var badge: String {
            switch self {
            case .hevc: return "HEVC"
            case .h264: return "H.264"
            }
        }
    }

    enum PacketKind: UInt8, Equatable, Sendable {
        case videoHEVC = 0x01
        case videoH264 = 0x02
        case audioPCM16 = 0x10
        case hello = 0x20
        case requestIDR = 0x21
        case ping = 0x22
        case pong = 0x23
        case keyEvent = 0x30
        case mouseRel = 0x31
        case mouseAbs = 0x32
        case gamepadState = 0x33
    }

    struct VideoFlags: OptionSet, Equatable, Sendable {
        let rawValue: UInt8
        static let keyframe = VideoFlags(rawValue: 1 << 0)
        static let config   = VideoFlags(rawValue: 1 << 1)
    }

    struct MouseButtons: OptionSet, Equatable, Sendable {
        let rawValue: UInt8
        static let left   = MouseButtons(rawValue: 1 << 0)
        static let right  = MouseButtons(rawValue: 1 << 1)
        static let middle = MouseButtons(rawValue: 1 << 2)
    }

    struct GamepadButtons: OptionSet, Equatable, Sendable {
        let rawValue: UInt16
        static let a     = GamepadButtons(rawValue: 1 << 0)
        static let b     = GamepadButtons(rawValue: 1 << 1)
        static let x     = GamepadButtons(rawValue: 1 << 2)
        static let y     = GamepadButtons(rawValue: 1 << 3)
        static let lb    = GamepadButtons(rawValue: 1 << 4)
        static let rb    = GamepadButtons(rawValue: 1 << 5)
        static let back  = GamepadButtons(rawValue: 1 << 6)
        static let start = GamepadButtons(rawValue: 1 << 7)
        static let guide = GamepadButtons(rawValue: 1 << 8)
        static let ls    = GamepadButtons(rawValue: 1 << 9)
        static let rs    = GamepadButtons(rawValue: 1 << 10)
        static let up    = GamepadButtons(rawValue: 1 << 11)
        static let down  = GamepadButtons(rawValue: 1 << 12)
        static let left  = GamepadButtons(rawValue: 1 << 13)
        static let right = GamepadButtons(rawValue: 1 << 14)
    }

    struct GamepadState: Equatable, Sendable {
        var buttons: GamepadButtons = []
        var lt: UInt8 = 0
        var rt: UInt8 = 0
        var lx: Int16 = 0
        var ly: Int16 = 0
        var rx: Int16 = 0
        var ry: Int16 = 0
    }

    struct VideoPacket: Equatable, Sendable {
        var codec: Codec
        var flags: VideoFlags
        var pktIdx: UInt16
        var pktCount: UInt16
        var sessionID: UInt32
        var frameID: UInt32
        var ptsUS: UInt64
        var payload: Data
    }

    struct AudioPacket: Equatable, Sendable {
        var flags: UInt8 = 0
        var sampleFrames: UInt16
        var sessionID: UInt32
        var seq: UInt32
        var ptsUS: UInt64
        var payload: Data
    }

    enum Packet: Equatable, Sendable {
        case video(VideoPacket)
        case audio(AudioPacket)
        case hello(sessionID: UInt32, seq: UInt32)
        case requestIDR(sessionID: UInt32, seq: UInt32)
        case ping(sessionID: UInt32, seq: UInt32, clientTSUS: UInt64)
        case pong(sessionID: UInt32, seq: UInt32, clientTSUS: UInt64)
        case keyEvent(sessionID: UInt32, seq: UInt32, keycode: UInt16, pressed: Bool)
        case mouseRel(sessionID: UInt32, seq: UInt32, dx: Int16, dy: Int16, wheel: Int16, buttons: MouseButtons)
        case mouseAbs(sessionID: UInt32, seq: UInt32, xNorm: UInt16, yNorm: UInt16, buttons: MouseButtons)
        case gamepadState(sessionID: UInt32, seq: UInt32, state: GamepadState)

        func encode() -> Data {
            switch self {
            case .video(let v):
                var d = Data(capacity: OPS1.videoHeaderSize + v.payload.count)
                d.append(contentsOf: OPS1.magic)
                d.append(v.codec.packetKind)
                d.append(v.flags.rawValue)
                appendBE(&d, v.pktIdx)
                appendBE(&d, v.pktCount)
                appendBE(&d, UInt16(0))
                appendBE(&d, v.sessionID)
                appendBE(&d, v.frameID)
                appendBE(&d, v.ptsUS)
                d.append(v.payload)
                return d

            case .audio(let a):
                var d = Data(capacity: OPS1.audioHeaderSize + a.payload.count)
                d.append(contentsOf: OPS1.magic)
                d.append(PacketKind.audioPCM16.rawValue)
                d.append(a.flags)
                appendBE(&d, a.sampleFrames)
                appendBE(&d, a.sessionID)
                appendBE(&d, a.seq)
                appendBE(&d, a.ptsUS)
                d.append(a.payload)
                return d

            case .hello(let sid, let seq):
                return encodeControl(kind: .hello, sessionID: sid, seq: seq, extraCapacity: 0)

            case .requestIDR(let sid, let seq):
                return encodeControl(kind: .requestIDR, sessionID: sid, seq: seq, extraCapacity: 0)

            case .ping(let sid, let seq, let ts):
                var d = encodeControl(kind: .ping, sessionID: sid, seq: seq, extraCapacity: 8)
                appendBE(&d, ts)
                return d

            case .pong(let sid, let seq, let ts):
                var d = encodeControl(kind: .pong, sessionID: sid, seq: seq, extraCapacity: 8)
                appendBE(&d, ts)
                return d

            case .keyEvent(let sid, let seq, let keycode, let pressed):
                var d = encodeControl(kind: .keyEvent, sessionID: sid, seq: seq, extraCapacity: 3)
                appendBE(&d, keycode)
                d.append(pressed ? 1 : 0)
                return d

            case .mouseRel(let sid, let seq, let dx, let dy, let wheel, let buttons):
                var d = encodeControl(kind: .mouseRel, sessionID: sid, seq: seq, extraCapacity: 7)
                appendBE(&d, UInt16(bitPattern: dx))
                appendBE(&d, UInt16(bitPattern: dy))
                appendBE(&d, UInt16(bitPattern: wheel))
                d.append(buttons.rawValue)
                return d

            case .mouseAbs(let sid, let seq, let xNorm, let yNorm, let buttons):
                var d = encodeControl(kind: .mouseAbs, sessionID: sid, seq: seq, extraCapacity: 5)
                appendBE(&d, xNorm)
                appendBE(&d, yNorm)
                d.append(buttons.rawValue)
                return d

            case .gamepadState(let sid, let seq, let s):
                var d = encodeControl(kind: .gamepadState, sessionID: sid, seq: seq, extraCapacity: 12)
                appendBE(&d, s.buttons.rawValue)
                d.append(s.lt)
                d.append(s.rt)
                appendBE(&d, UInt16(bitPattern: s.lx))
                appendBE(&d, UInt16(bitPattern: s.ly))
                appendBE(&d, UInt16(bitPattern: s.rx))
                appendBE(&d, UInt16(bitPattern: s.ry))
                return d
            }
        }

        static func decode(_ data: Data) -> Packet? {
            guard data.count >= 5 else { return nil }
            let b = [UInt8](data)
            guard b[0] == OPS1.magic[0], b[1] == OPS1.magic[1], b[2] == OPS1.magic[2], b[3] == OPS1.magic[3] else {
                return nil
            }
            guard let kind = PacketKind(rawValue: b[4]) else { return nil }

            switch kind {
            case .videoHEVC, .videoH264:
                guard b.count >= OPS1.videoHeaderSize else { return nil }
                let codec: Codec = kind == .videoHEVC ? .hevc : .h264
                let flags = VideoFlags(rawValue: b[5])
                let pktIdx = readU16BE(b, 6)
                let pktCount = readU16BE(b, 8)
                let sessionID = readU32BE(b, 12)
                let frameID = readU32BE(b, 16)
                let ptsUS = readU64BE(b, 20)
                let payload = data.subdata(in: OPS1.videoHeaderSize..<data.count)
                return .video(VideoPacket(
                    codec: codec, flags: flags, pktIdx: pktIdx, pktCount: pktCount,
                    sessionID: sessionID, frameID: frameID, ptsUS: ptsUS, payload: payload
                ))

            case .audioPCM16:
                guard b.count >= OPS1.audioHeaderSize else { return nil }
                let flags = b[5]
                let sampleFrames = readU16BE(b, 6)
                let sessionID = readU32BE(b, 8)
                let seq = readU32BE(b, 12)
                let ptsUS = readU64BE(b, 16)
                let payload = data.subdata(in: OPS1.audioHeaderSize..<data.count)
                return .audio(AudioPacket(
                    flags: flags, sampleFrames: sampleFrames, sessionID: sessionID,
                    seq: seq, ptsUS: ptsUS, payload: payload
                ))

            case .hello:
                guard b.count >= OPS1.controlHeaderSize else { return nil }
                return .hello(sessionID: readU32BE(b, 8), seq: readU32BE(b, 12))

            case .requestIDR:
                guard b.count >= OPS1.controlHeaderSize else { return nil }
                return .requestIDR(sessionID: readU32BE(b, 8), seq: readU32BE(b, 12))

            case .ping:
                guard b.count >= 24 else { return nil }
                return .ping(sessionID: readU32BE(b, 8), seq: readU32BE(b, 12), clientTSUS: readU64BE(b, 16))

            case .pong:
                guard b.count >= 24 else { return nil }
                return .pong(sessionID: readU32BE(b, 8), seq: readU32BE(b, 12), clientTSUS: readU64BE(b, 16))

            case .keyEvent:
                guard b.count >= 19 else { return nil }
                return .keyEvent(
                    sessionID: readU32BE(b, 8),
                    seq: readU32BE(b, 12),
                    keycode: readU16BE(b, 16),
                    pressed: b[18] != 0
                )

            case .mouseRel:
                guard b.count >= 23 else { return nil }
                return .mouseRel(
                    sessionID: readU32BE(b, 8),
                    seq: readU32BE(b, 12),
                    dx: Int16(bitPattern: readU16BE(b, 16)),
                    dy: Int16(bitPattern: readU16BE(b, 18)),
                    wheel: Int16(bitPattern: readU16BE(b, 20)),
                    buttons: MouseButtons(rawValue: b[22])
                )

            case .mouseAbs:
                guard b.count >= 21 else { return nil }
                return .mouseAbs(
                    sessionID: readU32BE(b, 8),
                    seq: readU32BE(b, 12),
                    xNorm: readU16BE(b, 16),
                    yNorm: readU16BE(b, 18),
                    buttons: MouseButtons(rawValue: b[20])
                )

            case .gamepadState:
                guard b.count >= 28 else { return nil }
                let state = GamepadState(
                    buttons: GamepadButtons(rawValue: readU16BE(b, 16)),
                    lt: b[18],
                    rt: b[19],
                    lx: Int16(bitPattern: readU16BE(b, 20)),
                    ly: Int16(bitPattern: readU16BE(b, 22)),
                    rx: Int16(bitPattern: readU16BE(b, 24)),
                    ry: Int16(bitPattern: readU16BE(b, 26))
                )
                return .gamepadState(sessionID: readU32BE(b, 8), seq: readU32BE(b, 12), state: state)
            }
        }

        private func encodeControl(kind: PacketKind, sessionID: UInt32, seq: UInt32, extraCapacity: Int) -> Data {
            var d = Data(capacity: OPS1.controlHeaderSize + extraCapacity)
            d.append(contentsOf: OPS1.magic)
            d.append(kind.rawValue)
            d.append(contentsOf: [0, 0, 0])
            appendBE(&d, sessionID)
            appendBE(&d, seq)
            return d
        }
    }

    // MARK: - Big-Endian Helpers

    private static func appendBE(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private static func appendBE(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8((v >> 24) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private static func appendBE(_ data: inout Data, _ v: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((v >> UInt64(shift)) & 0xFF))
        }
    }

    private static func readU16BE(_ b: [UInt8], _ o: Int) -> UInt16 {
        (UInt16(b[o]) << 8) | UInt16(b[o + 1])
    }

    private static func readU32BE(_ b: [UInt8], _ o: Int) -> UInt32 {
        (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
    }

    private static func readU64BE(_ b: [UInt8], _ o: Int) -> UInt64 {
        var out: UInt64 = 0
        for i in 0..<8 {
            out = (out << 8) | UInt64(b[o + i])
        }
        return out
    }
}

// MARK: - Frame Reassembler

/// Reassembles out-of-order MTU video chunks into complete Annex-B access units.
/// Detects packet loss / frame gaps and requests an immediate IDR recovery frame.
typealias OPSFrameReassembler = FrameReassembler

struct FrameReassembler: Sendable {
    struct AssembledFrame: Equatable, Sendable {
        var codec: OPS1.Codec
        var flags: OPS1.VideoFlags
        var frameID: UInt32
        var ptsUS: UInt64
        var data: Data
    }

    struct Result: Equatable, Sendable {
        var frame: AssembledFrame?
        var needsIDR: Bool
        var droppedFrames: Int
    }

    private struct InFlight {
        var codec: OPS1.Codec
        var flags: OPS1.VideoFlags
        var pktCount: Int
        var ptsUS: UInt64
        var chunks: [Data?]
        var received: Int
    }

    static let maxPacketsPerFrame = 1024
    static let maxInFlightFrames = 6

    private var inFlight: [UInt32: InFlight] = [:]
    private(set) var lastDeliveredFrameID: UInt32?
    private(set) var totalDroppedFrames: Int = 0
    private(set) var awaitingIDR: Bool = false

    mutating func reset() {
        inFlight.removeAll(keepingCapacity: false)
        lastDeliveredFrameID = nil
        awaitingIDR = false
    }

    mutating func ingest(_ packet: OPS1.VideoPacket) -> Result {
        let count = Int(packet.pktCount)
        let idx = Int(packet.pktIdx)
        guard count > 0, count <= Self.maxPacketsPerFrame, idx >= 0, idx < count else {
            return Result(frame: nil, needsIDR: false, droppedFrames: 0)
        }

        // Ignore duplicate/late packets from frames already delivered or superseded.
        if let last = lastDeliveredFrameID, packet.frameID <= last {
            return Result(frame: nil, needsIDR: false, droppedFrames: 0)
        }

        var entry = inFlight[packet.frameID] ?? InFlight(
            codec: packet.codec,
            flags: packet.flags,
            pktCount: count,
            ptsUS: packet.ptsUS,
            chunks: Array(repeating: nil, count: count),
            received: 0
        )
        guard entry.pktCount == count else {
            return Result(frame: nil, needsIDR: false, droppedFrames: 0)
        }

        entry.flags.formUnion(packet.flags)
        if entry.chunks[idx] == nil {
            entry.chunks[idx] = packet.payload
            entry.received += 1
        }
        inFlight[packet.frameID] = entry

        var dropped = 0
        var needsIDR = false

        // Evict stale incomplete frames if buffer exceeds sliding window.
        if inFlight.count > Self.maxInFlightFrames {
            let sortedIDs = inFlight.keys.sorted()
            let overflow = inFlight.count - Self.maxInFlightFrames
            for staleID in sortedIDs.prefix(overflow) where staleID != packet.frameID {
                inFlight.removeValue(forKey: staleID)
                dropped += 1
                needsIDR = true
                awaitingIDR = true
            }
        }

        guard entry.received == entry.pktCount else {
            if dropped > 0 { totalDroppedFrames += dropped }
            return Result(frame: nil, needsIDR: needsIDR, droppedFrames: dropped)
        }

        // Frame complete: concatenate chunks in packet order.
        inFlight.removeValue(forKey: packet.frameID)
        var totalBytes = 0
        for c in entry.chunks { totalBytes += c?.count ?? 0 }
        var combined = Data(capacity: totalBytes)
        for c in entry.chunks {
            if let c { combined.append(c) }
        }

        // Evict any older incomplete frames that were skipped by this completion.
        let olderIDs = inFlight.keys.filter { $0 < packet.frameID }
        for old in olderIDs {
            inFlight.removeValue(forKey: old)
            dropped += 1
        }

        // Detect monotonic frame-ID gap since the last delivered frame.
        if let last = lastDeliveredFrameID, packet.frameID > last &+ 1 {
            let gap = Int(packet.frameID - last - 1)
            dropped = max(dropped, gap)
        }

        let isKeyframe = entry.flags.contains(.keyframe)
        if dropped > 0 {
            totalDroppedFrames += dropped
            if !isKeyframe {
                needsIDR = true
                awaitingIDR = true
            }
        }
        if isKeyframe {
            awaitingIDR = false
        }

        lastDeliveredFrameID = packet.frameID
        if awaitingIDR {
            return Result(frame: nil, needsIDR: true, droppedFrames: dropped)
        }
        let frame = AssembledFrame(
            codec: entry.codec,
            flags: entry.flags,
            frameID: packet.frameID,
            ptsUS: entry.ptsUS,
            data: combined
        )
        return Result(frame: frame, needsIDR: needsIDR, droppedFrames: dropped)
    }
}

// MARK: - Annex-B -> AVCC / HVCC NALU Parser

/// Extracts HEVC (VPS/SPS/PPS) and H.264 (SPS/PPS) parameter sets from Annex-B access units
/// and packs slice NALUs with 4-byte big-endian length prefixes for VideoToolbox / AVSampleBufferDisplayLayer.
enum AnnexBParser {
    struct ParsedAccessUnit: Equatable, Sendable {
        var codec: OPS1.Codec
        var vps: Data?
        var sps: Data?
        var pps: Data?
        var isKeyframe: Bool
        /// 4-byte big-endian length-prefixed NALU stream (HVCC / AVCC sample payload).
        var sampleData: Data
    }

    /// Splits raw Annex-B bytes (handling both 3-byte `00 00 01` and 4-byte `00 00 00 01` start codes) into raw NALUs.
    static func splitNALUs(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        let n = bytes.count
        guard n >= 4 else { return [] }

        var starts: [(prefixStart: Int, payloadStart: Int)] = []
        var i = 0
        while i + 2 < n {
            if bytes[i] == 0 && bytes[i + 1] == 0 {
                if bytes[i + 2] == 1 {
                    starts.append((i, i + 3))
                    i += 3
                    continue
                } else if i + 3 < n && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                    starts.append((i, i + 4))
                    i += 4
                    continue
                }
            }
            i += 1
        }
        guard !starts.isEmpty else { return [] }

        var nalus: [Data] = []
        nalus.reserveCapacity(starts.count)
        for idx in 0..<starts.count {
            let begin = starts[idx].payloadStart
            let end = (idx + 1 < starts.count) ? starts[idx + 1].prefixStart : n
            if end > begin {
                nalus.append(Data(bytes[begin..<end]))
            }
        }
        return nalus
    }

    /// Parses an Annex-B access unit into parameter sets + 4-byte length-prefixed HVCC/AVCC sample bytes.
    static func parse(_ annexB: Data, codec: OPS1.Codec, flags: OPS1.VideoFlags = []) -> ParsedAccessUnit {
        let nalus = splitNALUs(annexB)
        var vps: Data?
        var sps: Data?
        var pps: Data?
        var isKeyframe = flags.contains(.keyframe)
        var sampleData = Data(capacity: annexB.count + nalus.count * 4)

        for nalu in nalus {
            guard let first = nalu.first else { continue }
            switch codec {
            case .hevc:
                let naluType = (first >> 1) & 0x3F
                switch naluType {
                case 32: vps = nalu; continue // VPS_NUT
                case 33: sps = nalu; continue // SPS_NUT
                case 34: pps = nalu; continue // PPS_NUT
                case 19, 20, 21: isKeyframe = true // IDR_W_RADL, IDR_N_LP, CRA_NUT
                default: break
                }
            case .h264:
                let naluType = first & 0x1F
                switch naluType {
                case 7: sps = nalu; continue // SPS
                case 8: pps = nalu; continue // PPS
                case 5: isKeyframe = true    // IDR slice
                default: break
                }
            }

            let len = UInt32(nalu.count)
            sampleData.append(UInt8((len >> 24) & 0xFF))
            sampleData.append(UInt8((len >> 16) & 0xFF))
            sampleData.append(UInt8((len >> 8) & 0xFF))
            sampleData.append(UInt8(len & 0xFF))
            sampleData.append(nalu)
        }

        return ParsedAccessUnit(
            codec: codec,
            vps: vps,
            sps: sps,
            pps: pps,
            isKeyframe: isKeyframe,
            sampleData: sampleData
        )
    }
}

// MARK: - USB HID -> Linux evdev Keycode Mapper

/// Maps USB HID keyboard usage IDs (`UIKeyboardHIDUsage.rawValue`) to Linux `input-event-codes.h` evdev keycodes.
enum GameStreamKeyMap {
    static let hidToEvdev: [Int: UInt16] = [
        // Letters A-Z (USB HID 0x04...0x1D)
        0x04: 30, 0x05: 48, 0x06: 46, 0x07: 32, 0x08: 18, 0x09: 33, 0x0A: 34, 0x0B: 35,
        0x0C: 23, 0x0D: 36, 0x0E: 37, 0x0F: 38, 0x10: 50, 0x11: 49, 0x12: 24, 0x13: 25,
        0x14: 16, 0x15: 19, 0x16: 31, 0x17: 20, 0x18: 22, 0x19: 47, 0x1A: 17, 0x1B: 45,
        0x1C: 21, 0x1D: 44,
        // Digits 1-0 (USB HID 0x1E...0x27)
        0x1E: 2, 0x1F: 3, 0x20: 4, 0x21: 5, 0x22: 6, 0x23: 7, 0x24: 8, 0x25: 9, 0x26: 10, 0x27: 11,
        // Return, Esc, Backspace, Tab, Space
        0x28: 28, 0x29: 1, 0x2A: 14, 0x2B: 15, 0x2C: 57,
        // Punctuation: - = [ ] \ ; ' ` , . /
        0x2D: 12, 0x2E: 13, 0x2F: 26, 0x30: 27, 0x31: 43, 0x33: 39, 0x34: 40, 0x35: 41,
        0x36: 51, 0x37: 52, 0x38: 53,
        // Caps Lock + F1-F12
        0x39: 58,
        0x3A: 59, 0x3B: 60, 0x3C: 61, 0x3D: 62, 0x3E: 63, 0x3F: 64,
        0x40: 65, 0x41: 66, 0x42: 67, 0x43: 68, 0x44: 87, 0x45: 88,
        // Navigation: Insert, Home, PgUp, Delete, End, PgDn, Right, Left, Down, Up
        0x49: 110, 0x4A: 102, 0x4B: 104, 0x4C: 111, 0x4D: 107, 0x4E: 109,
        0x4F: 106, 0x50: 105, 0x51: 108, 0x52: 103,
        // Modifiers: LCtrl, LShift, LAlt, LMeta, RCtrl, RShift, RAlt, RMeta
        0xE0: 29, 0xE1: 42, 0xE2: 56, 0xE3: 125,
        0xE4: 97, 0xE5: 54, 0xE6: 100, 0xE7: 126
    ]

    static func evdevCode(forHIDUsage usage: Int) -> UInt16? {
        hidToEvdev[usage]
    }
}

// MARK: - Launch Specification & SSH Handshake

/// Supported OPad GameStream bitrate tiers (default 50 Mbps, persisted in UserDefaults).
enum GameStreamBitrate {
    static let tiers: [Int] = [25, 50, 80]
    static let defaultMbps: Int = 50
    static let defaultsKey = "opad.gamestream.bitrateMbps"

    static func normalize(_ value: Int) -> Int {
        guard value > 0 else { return defaultMbps }
        if tiers.contains(value) { return value }
        return tiers.min(by: { abs($0 - value) < abs($1 - value) }) ?? defaultMbps
    }

    static func next(after current: Int) -> Int {
        let norm = normalize(current)
        guard let idx = tiers.firstIndex(of: norm) else { return defaultMbps }
        return tiers[(idx + 1) % tiers.count]
    }

    static func label(for mbps: Int) -> String {
        "\(normalize(mbps))M"
    }

    static func stored(in defaults: UserDefaults = .standard) -> Int {
        let saved = defaults.integer(forKey: defaultsKey)
        return saved > 0 ? normalize(saved) : defaultMbps
    }

    static func save(_ mbps: Int, in defaults: UserDefaults = .standard) {
        defaults.set(normalize(mbps), forKey: defaultsKey)
    }
}

/// Resolution ceiling for OPad GameStream: `1200p` (default, silky 120Hz) or `1600p` (Retina).
enum GameStreamResolution: String, Codable, Equatable, Sendable, CaseIterable {
    case r1200p = "1200p"
    case r1600p = "1600p"

    static let defaultResolution: GameStreamResolution = .r1200p
    static let defaultsKey = "opad.gamestream.resolution"

    var label: String { rawValue }

    var maxHeight: Int {
        switch self {
        case .r1200p: return 1200
        case .r1600p: return 1600
        }
    }

    var maxWidth: Int {
        switch self {
        case .r1200p: return 1920
        case .r1600p: return 2560
        }
    }

    func toggled() -> GameStreamResolution {
        self == .r1200p ? .r1600p : .r1200p
    }

    /// Computes even-aligned pixel dimensions preserving viewport aspect ratio within `(maxWidth, maxHeight)`.
    func targetSize(viewportWidth: Double, viewportHeight: Double, scale: Double) -> (width: Int, height: Int) {
        let rawW = max(640.0, viewportWidth * max(1.0, scale))
        let rawH = max(480.0, viewportHeight * max(1.0, scale))
        let ratio = min(1.0, min(Double(maxWidth) / rawW, Double(maxHeight) / rawH))
        let scaledW = Int((rawW * ratio).rounded())
        let scaledH = Int((rawH * ratio).rounded())
        let evenW = max(640, min(maxWidth, (scaledW / 2) * 2))
        let evenH = max(480, min(maxHeight, (scaledH / 2) * 2))
        return (evenW, evenH)
    }

    static func stored(in defaults: UserDefaults = .standard) -> GameStreamResolution {
        guard let raw = defaults.string(forKey: defaultsKey),
              let parsed = GameStreamResolution(rawValue: raw) else {
            return defaultResolution
        }
        return parsed
    }

    static func save(_ resolution: GameStreamResolution, in defaults: UserDefaults = .standard) {
        defaults.set(resolution.rawValue, forKey: defaultsKey)
    }
}

/// Pure 120 Hz hardware `CMTimebase` playout pacer.
/// Anchors the display layer timebase 8 ms (1 frame @ 120 Hz) behind incoming frame PTS so CoreAnimation
/// presents frames smoothly on VSync without Wi-Fi ±4 ms arrival jitter causing double/skipped refreshes,
/// and re-anchors cleanly if drift exceeds 25 ms so latency never accumulates.
struct GameStreamTimebasePacer: Sendable {
    static let targetLeadUS: Int64 = 8_000        // 8 ms (~1 frame @ 120 Hz)
    static let resyncThresholdUS: Int64 = 25_000  // 25 ms max drift before clean re-anchor

    enum Action: Equatable, Sendable {
        case keep
        case anchor(timebaseUS: Int64)
    }

    private(set) var basePTSUS: UInt64?
    private(set) var lastPTSUS: Int64?

    mutating func reset() {
        basePTSUS = nil
        lastPTSUS = nil
    }

    mutating func evaluate(framePTSUS: UInt64, currentTimebaseUS: Int64?) -> (ptsUS: Int64, action: Action) {
        guard let base = basePTSUS, let currentTB = currentTimebaseUS else {
            basePTSUS = framePTSUS
            lastPTSUS = 0
            return (0, .anchor(timebaseUS: -Self.targetLeadUS))
        }

        var relPTS: Int64 = framePTSUS >= base ? Int64(bitPattern: framePTSUS &- base) : ((lastPTSUS ?? 0) + 8_333)
        if let prev = lastPTSUS, relPTS <= prev {
            relPTS = prev + 1_000
        }
        lastPTSUS = relPTS

        let lead = relPTS - currentTB
        let drift = abs(lead - Self.targetLeadUS)
        if drift > Self.resyncThresholdUS {
            return (relPTS, .anchor(timebaseUS: relPTS - Self.targetLeadUS))
        }
        return (relPTS, .keep)
    }
}

enum GameStreamPreset: String, Codable, Equatable, Sendable, CaseIterable {
    case steam
    case heroic
    case desktop
    case testPattern = "test-pattern"
    case custom

    var title: String {
        switch self {
        case .steam: return "Steam (120Hz)"
        case .heroic: return "Heroic (120Hz)"
        case .desktop: return "Remote Desktop (120Hz)"
        case .testPattern: return "Stream Test Pattern (120Hz)"
        case .custom: return "Game Stream"
        }
    }

    var hostAppArg: String {
        switch self {
        case .steam: return "steam"
        case .heroic: return "heroic"
        case .desktop, .custom: return "desktop"
        case .testPattern: return "test-pattern"
        }
    }
}

/// Serialized into `Tile.address` for `TileKind.gameStream` tiles.
struct GameStreamRequest: Codable, Equatable, Sendable {
    var name: String
    var host: String? = nil
    var preset: GameStreamPreset = .steam
    var customApp: String? = nil
    var directHost: String? = nil
    var directPort: UInt16? = nil
    var sessionID: UInt32? = nil
    var fps: Int = 120
    var bitrateMbps: Int = GameStreamBitrate.defaultMbps
    var resolution: GameStreamResolution? = nil
    var codec: OPS1.Codec = .hevc
    var testPattern: Bool = false

    func encoded() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    static func decode(_ address: String?) -> GameStreamRequest? {
        guard let address, !address.isEmpty, let data = address.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(GameStreamRequest.self, from: data)
    }
}

struct GameStreamHandshake: Equatable, Sendable {
    var ok: Bool
    var port: UInt16
    var sessionID: UInt32
    var codec: OPS1.Codec
    var width: Int
    var height: Int
    var fps: Int
    var audioHz: Int
    var hostIP: String?
}

enum GameStreamLaunch {
    static let installCommand = "mkdir -p ~/.local/bin && curl -fsSL https://raw.githubusercontent.com/itskaitou/opad/main/tools/opad-stream-host/opad-stream-host -o ~/.local/bin/opad-stream-host && chmod 755 ~/.local/bin/opad-stream-host"

    /// Builds the remote SSH check + launch command for `opad-stream-host`.
    /// Always prepends `$HOME/.local/bin` to `$PATH` so non-interactive SSH shells find user-space installs.
    static func sshCommand(for request: GameStreamRequest, width: Int, height: Int, sessionID: UInt32? = nil) -> String {
        let w = max(640, min(3840, (width / 2) * 2))
        let h = max(480, min(2160, (height / 2) * 2))
        let fps = max(30, min(120, request.fps))
        let bitrate = max(5, min(100, request.bitrateMbps))
        let sid = sessionID ?? request.sessionID ?? 1
        let port = request.directPort ?? OPS1.defaultPort
        let appArg: String
        if request.testPattern || request.preset == .testPattern {
            appArg = "test-pattern"
        } else if let custom = request.customApp?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            appArg = custom
        } else {
            appArg = request.preset.hostAppArg
        }

        let args = [
            "--width", "\(w)",
            "--height", "\(h)",
            "--fps", "\(fps)",
            "--bitrate", "\(bitrate)",
            "--codec", request.codec.rawValue,
            "--port", "\(port)",
            "--session-id", "\(sid)",
            "--app", shellQuote(appArg)
        ].joined(separator: " ")

        return """
        PATH="$HOME/.local/bin:$PATH"; export PATH; \
        BIN="$(command -v opad-stream-host || true)"; \
        [ -z "$BIN" ] && [ -x "$HOME/.local/bin/opad-stream-host" ] && BIN="$HOME/.local/bin/opad-stream-host"; \
        if [ -z "$BIN" ]; then echo '{"ready":false,"ok":false,"error":"opad-stream-host_missing"}'; exit 127; fi; \
        exec "$BIN" \(args)
        """
    }

    /// Parses the JSON handshake emitted by `opad-stream-host` (supports both `ready` and `ok`,
    /// tolerates MOTD lines before JSON, and falls back to `fallbackSessionID` when omitted).
    static func parseHandshake(from stdout: String, fallbackSessionID: UInt32 = 1) -> GameStreamHandshake? {
        for rawLine in stdout.components(separatedBy: .newlines).reversed() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("{"), line.hasSuffix("}"),
                  let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            if let ready = obj["ready"] as? Bool, !ready { return nil }
            if let ok = obj["ok"] as? Bool, !ok { return nil }
            guard let portVal = (obj["port"] as? NSNumber)?.intValue,
                  (1...65535).contains(portVal) else { continue }
            let sidNum = (obj["session_id"] as? NSNumber) ?? (obj["sessionId"] as? NSNumber)
            let sessionID = sidNum?.uint32Value ?? fallbackSessionID
            let codecRaw = ((obj["codec"] as? String) ?? "hevc").lowercased()
            let codec: OPS1.Codec = codecRaw == "h264" ? .h264 : .hevc
            let width = (obj["width"] as? NSNumber)?.intValue ?? 1920
            let height = (obj["height"] as? NSNumber)?.intValue ?? 1200
            let fps = (obj["fps"] as? NSNumber)?.intValue ?? 120
            let audioHz = ((obj["audio_hz"] as? NSNumber) ?? (obj["audioHz"] as? NSNumber))?.intValue ?? OPS1.defaultAudioSampleRate
            let hostIP = (obj["host_ip"] as? String) ?? (obj["hostIp"] as? String)
            return GameStreamHandshake(
                ok: true,
                port: UInt16(portVal),
                sessionID: sessionID,
                codec: codec,
                width: width,
                height: height,
                fps: fps,
                audioHz: audioHz,
                hostIP: hostIP
            )
        }
        return nil
    }

    static func isMissingBinary(stdout: String, stderr: String, exitCode: Int) -> Bool {
        exitCode == 127
            || stdout.contains("opad-stream-host_missing")
            || stdout.contains("opad-stream_missing")
            || stderr.contains("command not found")
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

/// Pure PCM16 LE interleaved stereo -> non-interleaved Float32 L/R converter for AVAudioEngine.
enum GameStreamAudioConverter {
    static func deinterleavePCM16LE(_ data: Data, sampleFrames: Int) -> (left: [Float], right: [Float]) {
        guard sampleFrames > 0, data.count >= sampleFrames * 4 else { return ([], []) }
        var left = [Float](repeating: 0, count: sampleFrames)
        var right = [Float](repeating: 0, count: sampleFrames)
        let scale: Float = 1.0 / 32768.0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<sampleFrames {
                let o = i * 4
                let sL = Int16(bitPattern: UInt16(base[o]) | (UInt16(base[o + 1]) << 8))
                let sR = Int16(bitPattern: UInt16(base[o + 2]) | (UInt16(base[o + 3]) << 8))
                left[i] = Float(sL) * scale
                right[i] = Float(sR) * scale
            }
        }
        return (left, right)
    }
}

/// Maps Apple GCController stick/trigger floats to Linux evdev/uinput integer ranges.
/// Apple reports Y = +1.0 for UP and -1.0 for DOWN; Linux evdev ABS_Y/ABS_RY uses -32767 for UP and +32767 for DOWN.
enum GameStreamAxisMap {
    static func quantizeTrigger(_ value: Float) -> UInt8 {
        let clamped = max(0, min(1, value))
        return UInt8((clamped * 255.0).rounded())
    }

    static func quantizeX(_ value: Float) -> Int16 {
        let clamped = max(-1, min(1, value))
        return Int16((clamped * 32767.0).rounded())
    }

    static func quantizeY(_ value: Float) -> Int16 {
        let clamped = max(-1, min(1, -value))
        return Int16((clamped * 32767.0).rounded())
    }
}

/// Real-time safe stereo Float32 ring buffer for `AVAudioSourceNode` playback of OPS1 48 kHz PCM16 LE audio.
/// - Capacity: 16,384 stereo frames (~341 ms @ 48 kHz)
/// - Startup jitter cushion: 720 frames (~15 ms) before un-muting render pull
/// - Overflow trim cap: 1,680 frames (~35 ms) so latency never drifts under Wi-Fi bursts
final class PCMFloatRingBuffer: @unchecked Sendable {
    static let defaultCapacityFrames = 16_384
    static let defaultPrefillFrames = 720      // 15 ms @ 48 kHz
    static let defaultMaxBufferedFrames = 1_680 // 35 ms @ 48 kHz

    let capacity: Int
    let prefillFrames: Int
    let maxBufferedFrames: Int

    private var lock = os_unfair_lock_s()
    private var left: [Float]
    private var right: [Float]
    private var readIndex = 0
    private var writeIndex = 0
    private var count = 0
    private var prefilling = true
    private var muted = false

    init(
        capacity: Int = defaultCapacityFrames,
        prefillFrames: Int = defaultPrefillFrames,
        maxBufferedFrames: Int = defaultMaxBufferedFrames
    ) {
        self.capacity = max(256, capacity)
        self.prefillFrames = max(0, min(prefillFrames, self.capacity))
        self.maxBufferedFrames = max(max(256, self.prefillFrames), min(maxBufferedFrames, self.capacity))
        self.left = [Float](repeating: 0, count: self.capacity)
        self.right = [Float](repeating: 0, count: self.capacity)
    }

    var bufferedFrames: Int {
        os_unfair_lock_lock(&lock)
        let n = count
        os_unfair_lock_unlock(&lock)
        return n
    }

    func setMuted(_ isMuted: Bool) {
        os_unfair_lock_lock(&lock)
        muted = isMuted
        os_unfair_lock_unlock(&lock)
    }

    func reset() {
        os_unfair_lock_lock(&lock)
        readIndex = 0
        writeIndex = 0
        count = 0
        prefilling = prefillFrames > 0
        os_unfair_lock_unlock(&lock)
    }

    /// De-interleaves OPS1 signed 16-bit LE stereo PCM into the ring buffer, trimming overflow cleanly.
    func writePCM16LE(_ data: Data, sampleFrames: Int) {
        guard sampleFrames > 0, data.count >= sampleFrames * 4 else { return }
        let framesToWrite = min(sampleFrames, capacity)
        let startFrame = sampleFrames - framesToWrite
        let scale: Float = 1.0 / 32768.0

        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }

            for i in 0..<framesToWrite {
                let o = (startFrame + i) * 4
                let sL = Int16(bitPattern: UInt16(base[o]) | (UInt16(base[o + 1]) << 8))
                let sR = Int16(bitPattern: UInt16(base[o + 2]) | (UInt16(base[o + 3]) << 8))
                left[writeIndex] = Float(sL) * scale
                right[writeIndex] = Float(sR) * scale
                writeIndex += 1
                if writeIndex == capacity { writeIndex = 0 }
            }

            count += framesToWrite
            if count > maxBufferedFrames {
                let drop = count - maxBufferedFrames
                readIndex = (readIndex + drop) % capacity
                count = maxBufferedFrames
            }
            if prefilling && count >= prefillFrames {
                prefilling = false
            }
        }
    }

    /// Real-time render pull: zero heap allocations, non-blocking `os_unfair_lock_trylock` so the
    /// CoreAudio real-time thread never priority-inverts or stalls on rare UDP writer contention;
    /// fills silence cleanly on contention, mute, prefill, or underrun.
    @discardableResult
    func read(
        frameCount: Int,
        intoLeft dstLeft: UnsafeMutablePointer<Float>,
        intoRight dstRight: UnsafeMutablePointer<Float>
    ) -> Int {
        guard frameCount > 0 else { return 0 }
        guard os_unfair_lock_trylock(&lock) else {
            dstLeft.initialize(repeating: 0, count: frameCount)
            dstRight.initialize(repeating: 0, count: frameCount)
            return 0
        }
        defer { os_unfair_lock_unlock(&lock) }

        if muted || prefilling || count == 0 {
            dstLeft.initialize(repeating: 0, count: frameCount)
            dstRight.initialize(repeating: 0, count: frameCount)
            return 0
        }

        let toRead = min(frameCount, count)
        for i in 0..<toRead {
            dstLeft[i] = left[readIndex]
            dstRight[i] = right[readIndex]
            readIndex += 1
            if readIndex == capacity { readIndex = 0 }
        }
        count -= toRead

        if toRead < frameCount {
            (dstLeft + toRead).initialize(repeating: 0, count: frameCount - toRead)
            (dstRight + toRead).initialize(repeating: 0, count: frameCount - toRead)
        }
        if count == 0 && prefillFrames > 0 {
            prefilling = true
        }
        return toRead
    }

    /// Test seam to verify real-time `read` never blocks while the writer holds the lock.
    func withLockHeldForTesting(_ body: () -> Void) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        body()
    }
}

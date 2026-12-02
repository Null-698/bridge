import Foundation

enum BluetoothVoiceCodec {
    static let frameBytes = 83
    private static let samples = 160
    private static let steps = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253,
        279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166,
        1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428,
        4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289,
        16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    ]
    private static let indices = [-1, -1, -1, -1, 2, 4, 6, 8]

    static func encode(_ pcm: Data) -> Data {
        let linear = Array(pcm)
        var bytes = [UInt8](repeating: 0, count: frameBytes)
        if linear.allSatisfy({ $0 == 0 }) { return Data(bytes) }
        let first = downsample(linear, at: 0)
        var state = State(predictor: first, index: 30)
        put(first, into: &bytes, at: 0)
        bytes[2] = UInt8(state.index)
        for sample in 1..<samples {
            let difference = downsample(linear, at: sample) - state.predictor
            let step = steps[state.index]
            var level = abs(difference)
            var code = difference < 0 ? 8 : 0
            if level >= step { code |= 4; level -= step }
            if level >= step / 2 { code |= 2; level -= step / 2 }
            if level >= step / 4 { code |= 1 }
            _ = state.apply(code)
            let nibble = sample - 1
            bytes[3 + nibble / 2] |= UInt8(code << ((nibble & 1) * 4))
        }
        return Data(bytes)
    }

    static func decode(_ data: Data) -> Data? {
        guard data.count == frameBytes else { return nil }
        let bytes = Array(data)
        guard Int(bytes[2]) < steps.count else { return nil }
        var linear = [UInt8](repeating: 0, count: samples * 4)
        var previous = get(bytes, at: 0)
        var state = State(predictor: previous, index: Int(bytes[2]))
        put(previous, into: &linear, at: 0)
        put(previous, into: &linear, at: 2)
        for sample in 1..<samples {
            let nibble = sample - 1
            let code = Int(bytes[3 + nibble / 2] >> ((nibble & 1) * 4)) & 15
            let next = state.apply(code)
            put((previous + next) / 2, into: &linear, at: sample * 4)
            put(next, into: &linear, at: sample * 4 + 2)
            previous = next
        }
        return Data(linear)
    }

    private struct State {
        var predictor: Int
        var index: Int

        mutating func apply(_ code: Int) -> Int {
            let step = steps[index]
            var delta = step / 8
            if (code & 4) != 0 { delta += step }
            if (code & 2) != 0 { delta += step / 2 }
            if (code & 1) != 0 { delta += step / 4 }
            predictor = max(-32768, min(32767, predictor + ((code & 8) == 0 ? delta : -delta)))
            index = max(0, min(steps.count - 1, index + indices[code & 7]))
            return predictor
        }
    }

    private static func downsample(_ bytes: [UInt8], at sample: Int) -> Int {
        (get(bytes, at: sample * 4) + get(bytes, at: sample * 4 + 2)) / 2
    }

    private static func get(_ bytes: [UInt8], at offset: Int) -> Int {
        Int(Int16(bitPattern: UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)))
    }

    private static func put(_ value: Int, into bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }
}

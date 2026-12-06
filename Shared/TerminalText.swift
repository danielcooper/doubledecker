import Foundation

/// Turns raw terminal output into plain lines: drops escape sequences and
/// applies carriage returns and backspaces. Good for shells and logs; a
/// full-screen program's output comes out jumbled, since that needs a real
/// terminal emulator.
enum TerminalText {
    static func lastLines(of data: Data, count: Int) -> [String] {
        // Only the tail matters, but start far enough back to find whole lines.
        let tail = data.suffix(max(4096, count * 400))
        var lines: [[UInt8]] = []
        var line: [UInt8] = []
        var cursor = 0
        let bytes = [UInt8](tail)
        var index = 0

        func put(_ byte: UInt8) {
            if cursor < line.count {
                line[cursor] = byte
            } else {
                line.append(byte)
            }
            cursor += 1
        }

        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 0x1B: // ESC
                index += 1
                guard index < bytes.count else { break }
                let kind = bytes[index]
                if kind == 0x5B { // CSI: parameters, then a final byte 0x40-0x7E
                    index += 1
                    var parameters: [UInt8] = []
                    while index < bytes.count, !(0x40 ... 0x7E).contains(bytes[index]) {
                        parameters.append(bytes[index])
                        index += 1
                    }
                    if index < bytes.count {
                        let final = bytes[index]
                        if final == 0x4B { // EL: erase in line
                            line.removeSubrange(min(cursor, line.count)...)
                        } else if final == 0x47 || final == 0x48 || final == 0x66 { // cursor moves: start fresh
                            cursor = 0
                        } else if final == 0x4A { // ED: erase in display
                            if parameters == [0x32] || parameters == [0x33] { // 2J/3J: the whole screen
                                lines.removeAll()
                                line.removeAll()
                                cursor = 0
                            } else { // 0J: below the cursor
                                line.removeSubrange(min(cursor, line.count)...)
                            }
                        }
                    }
                } else if kind == 0x5D || kind == 0x50 || kind == 0x5F { // OSC, DCS, APC: up to BEL or ST
                    index += 1
                    while index < bytes.count, bytes[index] != 0x07 {
                        if bytes[index] == 0x1B, index + 1 < bytes.count, bytes[index + 1] == 0x5C {
                            index += 1
                            break
                        }
                        index += 1
                    }
                } else if kind == 0x28 || kind == 0x29 { // charset selection: one more byte
                    index += 1
                }
            case 0x0A: // LF
                lines.append(line)
                line = []
                cursor = 0
            case 0x0D: // CR
                cursor = 0
            case 0x08: // BS
                cursor = max(0, cursor - 1)
            case 0x09:
                put(0x20)
            case 0x00 ..< 0x20, 0x7F:
                break
            default:
                put(byte)
            }
            index += 1
        }
        if !line.isEmpty { lines.append(line) }

        let text = lines.map { String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        var trimmed = Array(text.drop { $0.isEmpty })
        while trimmed.last?.isEmpty == true { trimmed.removeLast() }
        return Array(trimmed.suffix(count))
    }
}

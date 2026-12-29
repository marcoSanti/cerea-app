/// What keys send, in the way xterm does it.
public enum TerminalKeys {
    public enum Key: Equatable, Sendable {
        case up, down, left, right, home, end, pageUp, pageDown, insert, delete, backspace, tab, enter, escape
        case function(Int)
    }

    public static func bytes(_ key: Key, shift: Bool = false, option: Bool = false, control: Bool = false,
                             applicationCursor: Bool = false) -> [UInt8] {
        let modifier = 1 + (shift ? 1 : 0) + (option ? 2 : 0) + (control ? 4 : 0)
        func csi(_ final: String) -> [UInt8] {
            if modifier > 1 { return Array("\u{1b}[1;\(modifier)\(final)".utf8) }
            return Array("\u{1b}\(applicationCursor ? "O" : "[")\(final)".utf8)
        }
        func tilde(_ number: Int) -> [UInt8] {
            Array("\u{1b}[\(number)\(modifier > 1 ? ";\(modifier)" : "")~".utf8)
        }
        switch key {
        case .up: return csi("A")
        case .down: return csi("B")
        case .right: return csi("C")
        case .left: return csi("D")
        case .home: return csi("H")
        case .end: return csi("F")
        case .pageUp: return tilde(5)
        case .pageDown: return tilde(6)
        case .insert: return tilde(2)
        case .delete: return tilde(3)
        case .backspace: return (option ? [0x1b] : []) + [control ? 0x08 : 0x7f]
        case .tab: return shift ? Array("\u{1b}[Z".utf8) : [0x09]
        case .enter: return (option ? [0x1b] : []) + [0x0d]
        case .escape: return [0x1b]
        case .function(let n):
            if (1...4).contains(n) {
                let final = ["P", "Q", "R", "S"][n - 1]
                return Array((modifier > 1 ? "\u{1b}[1;\(modifier)\(final)" : "\u{1b}O\(final)").utf8)
            }
            let codes = [5: 15, 6: 17, 7: 18, 8: 19, 9: 20, 10: 21, 11: 23, 12: 24]
            return codes[n].map(tilde) ?? []
        }
    }

    /// Control with a letter or one of the few signs that have a control code.
    public static func control(_ character: Character) -> UInt8? {
        guard let ascii = character.asciiValue else { return nil }
        switch ascii {
        case UInt8(ascii: "a")...UInt8(ascii: "z"): return ascii - 96
        case UInt8(ascii: "@")...UInt8(ascii: "_"): return ascii - 64
        case UInt8(ascii: " "), UInt8(ascii: "2"): return 0
        case UInt8(ascii: "?"): return 127
        default: return nil
        }
    }
}

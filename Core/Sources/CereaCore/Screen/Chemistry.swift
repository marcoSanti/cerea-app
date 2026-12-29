/// The simple part of `\ce`: formulas with their counts and charges, and reaction arrows.
enum Chemistry {
    static func node(_ source: String) -> MathNode? {
        guard source.count <= 300 else { return nil }
        let chars = Array(source)
        var items: [MathNode] = []
        var at = 0
        func word(_ text: String) -> Bool {
            let wanted = Array(text)
            guard at + wanted.count <= chars.count, Array(chars[at..<at + wanted.count]) == wanted else { return false }
            at += wanted.count
            return true
        }
        /// Puts a mark on what came last.
        func mark(_ value: String, up: Bool) -> Bool {
            guard let last = items.popLast() else { return false }
            var base = last, sub: MathNode?, sup: MathNode?
            if case .scripts(let b, let s, let p, _) = last { (base, sub, sup) = (b, s, p) }
            if up { sup = .atom(value, .upright) } else { sub = .atom(value, .upright) }
            items.append(.scripts(base: base, sub: sub, sup: sup, limits: false))
            return true
        }
        var attached = false
        while at < chars.count {
            let c = chars[at]
            if word("<=>") { items.append(.atom("⇌", .spaced)); attached = false; continue }
            if word("<->") { items.append(.atom("↔", .spaced)); attached = false; continue }
            if word("->") { items.append(.atom("→", .spaced)); attached = false; continue }
            if word("<-") { items.append(.atom("←", .spaced)); attached = false; continue }
            if c == " " { at += 1; attached = false; continue }
            if c.isNumber {
                var number = ""
                while at < chars.count, chars[at].isNumber { number.append(chars[at]); at += 1 }
                // After an element a count, before one an amount.
                if attached { guard mark(number, up: false) else { return nil } }
                else { items.append(.atom(number, .upright)); items.append(.space(0.17)) }
                continue
            }
            if c.isLetter {
                var name = String(c)
                at += 1
                if c.isUppercase { while at < chars.count, chars[at].isLowercase { name.append(chars[at]); at += 1 } }
                items.append(.atom(name, .upright))
                attached = true
                continue
            }
            if c == ")" || c == "]" { items.append(.atom(String(c), .upright)); attached = true; at += 1; continue }
            if c == "(" || c == "[" { items.append(.atom(String(c), .upright)); attached = false; at += 1; continue }
            if c == "^" || c == "_" {
                at += 1
                var value = ""
                if at < chars.count, chars[at] == "{" {
                    at += 1
                    while at < chars.count, chars[at] != "}" { value.append(chars[at]); at += 1 }
                    at += 1
                } else {
                    while at < chars.count, chars[at].isNumber || chars[at] == "+" || chars[at] == "-" { value.append(chars[at]); at += 1 }
                }
                guard !value.isEmpty, mark(value.replacing("-", with: "−"), up: c == "^") else { return nil }
                continue
            }
            if c == "+" || c == "-" {
                at += 1
                if attached, at >= chars.count || chars[at] == " " || chars[at] == ")" || chars[at] == "]" {
                    guard mark(c == "-" ? "−" : "+", up: true) else { return nil }
                } else {
                    items.append(.atom(c == "-" ? "−" : "+", c == "+" ? .spaced : .upright))
                    attached = false
                }
                continue
            }
            if c == "." || c == "*" { items.append(.atom("·", .upright)); attached = false; at += 1; continue }
            return nil
        }
        return .row(items)
    }
}

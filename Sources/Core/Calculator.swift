import Foundation

/// Tiny safe expression evaluator: + - * / % ^, parentheses, sqrt/sin/cos/tan/log/ln/abs/round/floor/ceil, pi, e.
public enum Calculator {
    public static func evaluate(_ input: String) -> Double? {
        let s = input.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: ",", with: ".").lowercased()
        // must look like math: contains a digit and an operator or function
        guard s.contains(where: { $0.isNumber }) || s.contains("pi") else { return nil }
        guard s.contains(where: { "+-*/^%(".contains($0) }) || ["sqrt", "sin", "cos", "tan", "log", "ln", "abs"].contains(where: s.contains) else { return nil }
        var p = Parser(Array(s.filter { !$0.isWhitespace }))
        guard let v = p.expr(), p.i == p.c.count, v.isFinite else { return nil }
        return v
    }

    public static func format(_ v: Double) -> String {
        if v == v.rounded() && abs(v) < 1e15 { return String(Int64(v)) }
        let f = NumberFormatter()
        f.maximumSignificantDigits = 12
        f.usesSignificantDigits = true
        f.numberStyle = abs(v) >= 1e15 || abs(v) < 1e-6 ? .scientific : .decimal
        f.usesGroupingSeparator = false
        f.decimalSeparator = "."
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }

    private struct Parser {
        let c: [Character]; var i = 0
        init(_ c: [Character]) { self.c = c }
        var peek: Character? { i < c.count ? c[i] : nil }

        mutating func expr() -> Double? {
            guard var l = term() else { return nil }
            while let ch = peek, ch == "+" || ch == "-" {
                i += 1
                guard let r = term() else { return nil }
                l = ch == "+" ? l + r : l - r
            }
            return l
        }
        mutating func term() -> Double? {
            guard var l = power() else { return nil }
            while let ch = peek, ch == "*" || ch == "/" || ch == "%" || ch == "(" || ch.isLetter {
                if ch == "(" || ch.isLetter {        // implicit multiplication: 2(3), 2pi
                    guard let r = power() else { return nil }
                    l *= r; continue
                }
                i += 1
                guard let r = power() else { return nil }
                switch ch { case "*": l *= r; case "/": l /= r; default: l = l.truncatingRemainder(dividingBy: r) }
            }
            return l
        }
        mutating func power() -> Double? {
            guard let b = unary() else { return nil }
            if peek == "^" { i += 1; guard let e = power() else { return nil }; return pow(b, e) }
            if peek == "*" && i + 1 < c.count && c[i + 1] == "*" { i += 2; guard let e = power() else { return nil }; return pow(b, e) }
            return b
        }
        mutating func unary() -> Double? {
            if peek == "-" { i += 1; return unary().map { -$0 } }
            if peek == "+" { i += 1; return unary() }
            return atom()
        }
        mutating func atom() -> Double? {
            guard let ch = peek else { return nil }
            if ch == "(" {
                i += 1
                guard let v = expr(), peek == ")" else { return nil }
                i += 1; return v
            }
            if ch.isNumber || ch == "." {
                var j = i
                while j < c.count, c[j].isNumber || c[j] == "." { j += 1 }
                if j < c.count, c[j] == "e", j + 1 < c.count, c[j + 1].isNumber || c[j + 1] == "-" {
                    j += 2; while j < c.count, c[j].isNumber { j += 1 }
                }
                let v = Double(String(c[i..<j])); i = j
                if peek == "%" && (i + 1 >= c.count || !(c[i + 1].isNumber || c[i + 1] == "(")) { i += 1; return v.map { $0 / 100 } }
                return v
            }
            if ch.isLetter {
                var j = i
                while j < c.count, c[j].isLetter || c[j].isNumber { j += 1 }
                let name = String(c[i..<j]); i = j
                switch name {
                case "pi": return .pi
                case "e": return M_E
                default:
                    guard peek == "(" else { return nil }
                    guard let a = atom() else { return nil }
                    switch name {
                    case "sqrt": return sqrt(a); case "sin": return sin(a); case "cos": return cos(a); case "tan": return tan(a)
                    case "log": return log10(a); case "ln": return log(a); case "abs": return abs(a)
                    case "round": return a.rounded(); case "floor": return floor(a); case "ceil": return ceil(a)
                    default: return nil
                    }
                }
            }
            return nil
        }
    }
}

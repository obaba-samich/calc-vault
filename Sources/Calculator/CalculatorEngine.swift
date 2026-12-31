import Foundation

/// A classic pocket-calculator engine: operator precedence, repeat equals, percent of the
/// left-hand side, brackets, memory and the scientific functions.
struct CalculatorEngine {
    enum Op: Hashable {
        case add, subtract, multiply, divide, power, reversePower, root, logBase, exponent

        var precedence: Int {
            switch self {
            case .add, .subtract: return 1
            case .multiply, .divide: return 2
            case .power, .reversePower, .root, .logBase: return 3
            case .exponent: return 4
            }
        }

        func apply(_ a: Double, _ b: Double) -> Double {
            switch self {
            case .add: return a + b
            case .subtract: return a - b
            case .multiply: return a * b
            case .divide: return b == 0 ? .nan : a / b
            case .power: return Foundation.pow(a, b)
            case .reversePower: return Foundation.pow(b, a)
            case .root:
                // Odd roots of negative numbers are real (∛−8 = −2) but pow() returns NaN for them.
                if a < 0, b.truncatingRemainder(dividingBy: 2).magnitude == 1 { return -Foundation.pow(-a, 1 / b) }
                return Foundation.pow(a, 1 / b)
            case .logBase: return Foundation.log(a) / Foundation.log(b)
            case .exponent: return a * Foundation.pow(10, b)
            }
        }
    }

    enum Function: Hashable {
        case square, cube, exp, tenPower, twoPower, reciprocal, squareRoot, cubeRoot
        case ln, log10, log2, factorial
        case sin, cos, tan, asin, acos, atan
        case sinh, cosh, tanh, asinh, acosh, atanh
    }

    private struct Pending {
        var lhs: Double
        var op: Op
    }

    private(set) var entry: String?
    private(set) var value: Double = 0
    private(set) var activeOp: Op?
    private(set) var memory: Double = 0
    private(set) var isError = false
    var usesDegrees = true

    private var stack: [Pending] = []
    private var frames: [[Pending]] = []
    private var repeated: (op: Op, operand: Double)?

    var clearsEntryOnly: Bool { entry != nil && !isError }

    // MARK: Keys

    mutating func digit(_ d: Int, limit: Int = 9) {
        if isError { clearAll() }
        if let current = entry {
            guard current.filter(\.isNumber).count < limit else { return }
            if current == "0" { entry = "\(d)" }
            else if current == "-0" { entry = "-\(d)" }
            else { entry = current + "\(d)" }
        } else {
            entry = "\(d)"
        }
        activeOp = nil
        value = Double(entry ?? "0") ?? 0
    }

    mutating func decimalPoint(limit: Int = 9) {
        if isError { clearAll() }
        let current = entry ?? "0"
        guard !current.contains("."), current.filter(\.isNumber).count < limit else { return }
        entry = current + "."
        activeOp = nil
        value = Double(current) ?? 0
    }

    mutating func backspace() {
        guard var current = entry else { return }
        current.removeLast()
        if current.isEmpty || current == "-" { current = "0" }
        entry = current
        value = Double(current) ?? 0
    }

    mutating func operate(_ op: Op) {
        guard !isError else { return }
        if activeOp != nil, let last = stack.popLast() { value = last.lhs }
        reduce(downTo: op.precedence)
        stack.append(Pending(lhs: value, op: op))
        activeOp = op
        entry = nil
        check()
    }

    mutating func equals() {
        guard !isError else { return }
        while !frames.isEmpty { closeBracket() }
        if let top = stack.last {
            repeated = (top.op, value)
            reduce(downTo: 0)
        } else if let repeated {
            value = repeated.op.apply(value, repeated.operand)
        }
        finishValue()
    }

    mutating func percent() {
        guard !isError else { return }
        if let top = stack.last, top.op == .add || top.op == .subtract {
            value = top.lhs * value / 100
        } else {
            value /= 100
        }
        finishValue()
    }

    mutating func toggleSign() {
        guard !isError else { return }
        if let current = entry {
            entry = current.hasPrefix("-") ? String(current.dropFirst()) : "-" + current
            value = Double(entry ?? "0") ?? 0
        } else if activeOp != nil || value == 0 {
            entry = "-0"
            value = 0
            activeOp = nil
        } else {
            value = -value
        }
    }

    mutating func clear() {
        if clearsEntryOnly {
            entry = nil
            value = 0
            activeOp = stack.last?.op
        } else {
            clearAll()
        }
    }

    mutating func clearAll() {
        entry = nil
        value = 0
        activeOp = nil
        isError = false
        stack = []
        frames = []
        repeated = nil
    }

    mutating func openBracket() {
        guard !isError else { return }
        frames.append(stack)
        stack = []
        entry = nil
        value = 0
        activeOp = nil
    }

    mutating func closeBracket() {
        guard !isError, let outer = frames.popLast() else { return }
        reduce(downTo: 0)
        stack = outer
        finishValue()
    }

    mutating func apply(_ function: Function) {
        guard !isError else { return }
        value = evaluate(function, value)
        finishValue()
    }

    /// π, e and Rand: drop a ready-made number in as the current operand.
    mutating func insert(_ constant: Double) {
        if isError { clearAll() }
        value = constant
        finishValue()
    }

    mutating func memoryClear() { memory = 0 }
    mutating func memoryAdd() { if !isError { memory += value; entry = nil } }
    mutating func memorySubtract() { if !isError { memory -= value; entry = nil } }
    mutating func memoryRecall() { insert(memory) }

    // MARK: Internals

    private mutating func reduce(downTo precedence: Int) {
        while let top = stack.last, top.op.precedence >= precedence {
            value = top.op.apply(top.lhs, value)
            stack.removeLast()
        }
    }

    private mutating func finishValue() {
        entry = nil
        activeOp = nil
        check()
    }

    private mutating func check() {
        if !value.isFinite {
            clearAll()
            isError = true
        }
    }

    private func evaluate(_ f: Function, _ x: Double) -> Double {
        let toRadians = usesDegrees ? Double.pi / 180 : 1
        // sin(180°) should read 0, not 1.2e-16.
        func snap(_ v: Double) -> Double { abs(v) < 1e-15 ? 0 : v }
        switch f {
        case .square: return x * x
        case .cube: return x * x * x
        case .exp: return Foundation.exp(x)
        case .tenPower: return Foundation.pow(10, x)
        case .twoPower: return Foundation.pow(2, x)
        case .reciprocal: return x == 0 ? .nan : 1 / x
        case .squareRoot: return x.squareRoot()
        case .cubeRoot: return Foundation.cbrt(x)
        case .ln: return Foundation.log(x)
        case .log10: return Foundation.log10(x)
        case .log2: return Foundation.log2(x)
        case .factorial:
            guard x >= 0, x <= 170 else { return .nan }
            if x == x.rounded() { return x < 2 ? 1 : (2...Int(x)).reduce(1.0) { $0 * Double($1) } }
            return Foundation.tgamma(x + 1)
        case .sin: return snap(Foundation.sin(x * toRadians))
        case .cos: return snap(Foundation.cos(x * toRadians))
        case .tan:
            let c = snap(Foundation.cos(x * toRadians))
            return c == 0 ? .nan : snap(Foundation.sin(x * toRadians)) / c
        case .asin: return Foundation.asin(x) / toRadians
        case .acos: return Foundation.acos(x) / toRadians
        case .atan: return Foundation.atan(x) / toRadians
        case .sinh: return Foundation.sinh(x)
        case .cosh: return Foundation.cosh(x)
        case .tanh: return Foundation.tanh(x)
        case .asinh: return Foundation.asinh(x)
        case .acosh: return Foundation.acosh(x)
        case .atanh: return Foundation.atanh(x)
        }
    }

    // MARK: Display

    func display(digits: Int = 9, locale: Locale = .current) -> String {
        if isError { return "Error" }
        if let entry { return Self.format(entry: entry, locale: locale) }
        return Self.format(value, digits: digits, locale: locale)
    }

    static func format(entry: String, locale: Locale) -> String {
        let negative = entry.hasPrefix("-")
        let body = negative ? String(entry.dropFirst()) : entry
        let parts = body.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let grouping = locale.groupingSeparator ?? ","
        var whole = ""
        for (i, c) in parts[0].reversed().enumerated() {
            if i > 0, i % 3 == 0 { whole = grouping + whole }
            whole = String(c) + whole
        }
        var out = (negative ? "-" : "") + whole
        if parts.count > 1 { out += (locale.decimalSeparator ?? ".") + parts[1] }
        return out
    }

    static func format(_ value: Double, digits: Int, locale: Locale) -> String {
        if value == 0 { return "0" }
        let size = abs(value)
        if size >= Foundation.pow(10, Double(digits)) || size < 1e-5 {
            let raw = String(format: "%.\(max(digits - 4, 2))e", value)
            let parts = raw.split(separator: "e")
            var mantissa = String(parts[0])
            if mantissa.contains(".") {
                while mantissa.hasSuffix("0") { mantissa.removeLast() }
                if mantissa.hasSuffix(".") { mantissa.removeLast() }
            }
            mantissa = mantissa.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
            return "\(mantissa)e\(Int(parts[1]) ?? 0)"
        }
        let wholeDigits = max(1, Int(Foundation.log10(max(size, 1))) + 1)
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.minusSign = "-"
        formatter.maximumFractionDigits = max(0, digits - wholeDigits)
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

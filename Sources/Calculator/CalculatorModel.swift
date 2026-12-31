import SwiftUI

enum CalcKey: Hashable {
    case digit(Int), point, op(CalculatorEngine.Op), equals, clear, sign, percent
    case fn(CalculatorEngine.Function), openBracket, closeBracket
    case memoryClear, memoryAdd, memorySubtract, memoryRecall
    case second, degrees, pi, e, random
}

@MainActor @Observable
final class CalculatorModel {
    private(set) var engine = CalculatorEngine()
    var second = false

    /// Digits exactly as typed since the last other key, so a code can start with zeros.
    @ObservationIgnored private(set) var typed = ""

    func press(_ key: CalcKey, digitLimit: Int) {
        if case .digit(let d) = key {
            typed += "\(d)"
            engine.digit(d, limit: digitLimit)
            return
        }
        if key != .equals { typed = "" }
        switch key {
        case .digit: break
        case .point: engine.decimalPoint(limit: digitLimit)
        case .op(let op): engine.operate(op)
        case .equals: engine.equals()
        case .clear: engine.clear()
        case .sign: engine.toggleSign()
        case .percent: engine.percent()
        case .fn(let f): engine.apply(f)
        case .openBracket: engine.openBracket()
        case .closeBracket: engine.closeBracket()
        case .memoryClear: engine.memoryClear()
        case .memoryAdd: engine.memoryAdd()
        case .memorySubtract: engine.memorySubtract()
        case .memoryRecall: engine.memoryRecall()
        case .second: second.toggle()
        case .degrees: engine.usesDegrees.toggle()
        case .pi: engine.insert(.pi)
        case .e: engine.insert(M_E)
        case .random: engine.insert(.random(in: 0..<1))
        }
    }

    func forgetTyped() { typed = "" }

    func backspace() {
        typed = String(typed.dropLast())
        engine.backspace()
    }

    func reset() {
        typed = ""
        engine.clearAll()
    }
}

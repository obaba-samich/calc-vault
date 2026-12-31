import XCTest
@testable import Calculator

final class EngineTests: XCTestCase {
    /// Runs keys like "2+3x4=" and returns the display. n = ±, c = clear, b = backspace.
    private func run(_ keys: String) -> String {
        var e = CalculatorEngine()
        for k in keys {
            switch k {
            case "0"..."9": e.digit(k.wholeNumberValue!)
            case ".": e.decimalPoint()
            case "+": e.operate(.add)
            case "-": e.operate(.subtract)
            case "x": e.operate(.multiply)
            case "/": e.operate(.divide)
            case "^": e.operate(.power)
            case "r": e.operate(.root)
            case "=": e.equals()
            case "%": e.percent()
            case "n": e.toggleSign()
            case "c": e.clear()
            case "b": e.backspace()
            case "(": e.openBracket()
            case ")": e.closeBracket()
            case "s": e.apply(.squareRoot)
            case "!": e.apply(.factorial)
            default: XCTFail("unknown key \(k)")
            }
        }
        return e.display(locale: Locale(identifier: "en_US"))
    }

    func testArithmetic() {
        let cases = [
            "": "0", "12345": "12,345", "0.1+0.2=": "0.3", "2+3x4=": "14", "2x3+4=": "10", "9-4-3=": "2",
            "7x8=": "56", "1/3=": "0.33333333", "5/0=": "Error", "5/0=7": "7", "5/0=c": "0",
            "2+3===": "11", "10x2==": "40", "5+=": "10", "5+x3=": "15", "2+3x+": "5",
            "100+50%=": "150", "200x10%=": "20", "50%": "0.5",
            "5n": "-5", "5n+3=": "-2", "3+n2=": "1", "8=n": "-8", "n5": "-5",
            "12c": "0", "5+3c4=": "9", "5+3cc4=": "4", "123b": "12", "1b": "0",
            "(2+3)x4=": "20", "2x(3+4)=": "14", "2x(3+4=": "14", "((2))=": "2",
            "2^10=": "1,024", "8r3=": "2", "8nr3=": "-2", "9s": "3", "4ns": "Error", "5!": "120",
            "999999999x999999999=": "1e18", "1234567890": "123,456,789", "1.50": "1.50", "1.": "1.", ".5": "0.5",
            "00": "0", "5+3=2": "2", "5+3=2=": "5",
        ]
        for (keys, want) in cases { XCTAssertEqual(run(keys), want, keys) }
    }

    func testTrig() {
        var e = CalculatorEngine()
        e.insert(180); e.apply(.sin)
        XCTAssertEqual(e.value, 0)
        e.insert(90); e.apply(.tan)
        XCTAssertTrue(e.isError)
        e.clear()
        e.usesDegrees = false
        e.insert(.pi / 2); e.apply(.sin)
        XCTAssertEqual(e.value, 1, accuracy: 1e-12)
    }
}

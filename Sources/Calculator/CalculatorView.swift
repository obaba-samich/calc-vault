import SwiftUI

struct CalculatorView: View {
    let model: CalculatorModel
    var onKey: (CalcKey) -> Void = { _ in }
    var onHold: (CalcKey) -> Void = { _ in }
    @AppStorage(Prefs.holdSeconds) private var holdSeconds = 0.6

    var body: some View {
        GeometryReader { geo in
            if geo.size.width > geo.size.height {
                landscape(geo.size)
            } else {
                portrait(geo.size)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    // MARK: Portrait

    private func portrait(_ size: CGSize) -> some View {
        let gap: CGFloat = 13
        let side = min((size.width - gap * 5) / 4, (size.height * 0.68 - gap * 5) / 5)
        let width = side * 4 + gap * 3
        return VStack(spacing: gap) {
            Spacer(minLength: 0)
            display(size: 92, digits: 9)
                .frame(width: width - 12)
            ForEach(Array(basicRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: gap) {
                    ForEach(row, id: \.self) { key in
                        button(key, width: key == .digit(0) ? side * 2 + gap : side, height: side,
                               font: side * 0.44, digits: 9)
                    }
                }
            }
        }
        .padding(.bottom, gap * 1.5)
        .frame(width: size.width, height: size.height)
    }

    private var basicRows: [[CalcKey]] {
        [[.clear, .sign, .percent, .op(.divide)],
         [.digit(7), .digit(8), .digit(9), .op(.multiply)],
         [.digit(4), .digit(5), .digit(6), .op(.subtract)],
         [.digit(1), .digit(2), .digit(3), .op(.add)],
         [.digit(0), .point, .equals]]
    }

    // MARK: Landscape (scientific)

    private func landscape(_ size: CGSize) -> some View {
        let gap: CGFloat = 7
        let width = (size.width - gap * 11) / 10
        let height = (size.height * 0.8 - gap * 5) / 5
        return VStack(spacing: gap) {
            display(size: size.height * 0.16, digits: 15)
                .frame(maxHeight: .infinity)
                .padding(.horizontal, 16)
                .overlay(alignment: .bottomLeading) {
                    if !model.engine.usesDegrees {
                        Text("Rad").font(.footnote).foregroundStyle(.white).padding(.leading, 16)
                    }
                }
            ForEach(Array(scientificRows.enumerated()), id: \.offset) { i, row in
                HStack(spacing: gap) {
                    ForEach(row + basicRows[i], id: \.self) { key in
                        button(key, width: key == .digit(0) ? width * 2 + gap : width, height: height,
                               font: row.contains(key) ? height * 0.36 : height * 0.5, digits: 15,
                               scientific: row.contains(key))
                    }
                }
            }
        }
        .padding(.bottom, gap)
        .frame(width: size.width, height: size.height)
    }

    private var scientificRows: [[CalcKey]] {
        let s = model.second
        return [
            [.openBracket, .closeBracket, .memoryClear, .memoryAdd, .memorySubtract, .memoryRecall],
            [.second, .fn(.square), .fn(.cube), .op(.power),
             s ? .op(.reversePower) : .fn(.exp), s ? .fn(.twoPower) : .fn(.tenPower)],
            [.fn(.reciprocal), .fn(.squareRoot), .fn(.cubeRoot), .op(.root),
             s ? .op(.logBase) : .fn(.ln), s ? .fn(.log2) : .fn(.log10)],
            [.fn(.factorial), s ? .fn(.asin) : .fn(.sin), s ? .fn(.acos) : .fn(.cos),
             s ? .fn(.atan) : .fn(.tan), .e, .op(.exponent)],
            [.degrees, s ? .fn(.asinh) : .fn(.sinh), s ? .fn(.acosh) : .fn(.cosh),
             s ? .fn(.atanh) : .fn(.tanh), .pi, .random],
        ]
    }

    // MARK: Pieces

    private func display(size: CGFloat, digits: Int) -> some View {
        let text = model.engine.display(digits: digits)
        return Text(text)
            .font(.system(size: size, weight: .light))
            .monospacedDigit()
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.35)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 20).onEnded { drag in
                if abs(drag.translation.width) > abs(drag.translation.height) { model.backspace() }
            })
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = text.filter { !$0.isWhitespace && $0 != "," }
                }
            }
            .accessibilityIdentifier("display")
    }

    private func button(_ key: CalcKey, width: CGFloat, height: CGFloat, font: CGFloat, digits: Int,
                        scientific: Bool = false) -> some View {
        let highlighted = isHighlighted(key)
        return Button {
            model.press(key, digitLimit: digits)
            onKey(key)
        } label: {
            label(key, font: font)
                .foregroundStyle(foreground(key, highlighted, scientific))
                .frame(width: width, height: height)
                .padding(.trailing, 0)
        }
        .buttonStyle(CalcButtonStyle(color: background(key, highlighted, scientific)))
        // A finger drifts a little during a long hold.
        .simultaneousGesture(LongPressGesture(minimumDuration: holdSeconds, maximumDistance: 40).onEnded { _ in onHold(key) })
        .accessibilityLabel(accessibilityName(key))
        .accessibilityIdentifier("key.\(accessibilityName(key))")
    }

    private func isHighlighted(_ key: CalcKey) -> Bool {
        switch key {
        case .op(let op): return model.engine.activeOp == op
        case .second: return model.second
        case .memoryRecall: return model.engine.memory != 0
        default: return false
        }
    }

    private func background(_ key: CalcKey, _ on: Bool, _ scientific: Bool) -> Color {
        if scientific { return on ? Color(white: 0.6) : Color(white: 0.13) }
        switch key {
        case .op, .equals: return on ? .white : Color(red: 1, green: 0.62, blue: 0.04)
        case .clear, .sign, .percent: return Color(white: 0.65)
        default: return Color(white: 0.2)
        }
    }

    private func foreground(_ key: CalcKey, _ on: Bool, _ scientific: Bool) -> Color {
        if scientific { return on ? .black : .white }
        switch key {
        case .op, .equals: return on ? Color(red: 1, green: 0.62, blue: 0.04) : .white
        case .clear, .sign, .percent: return .black
        default: return .white
        }
    }

    @ViewBuilder
    private func label(_ key: CalcKey, font: CGFloat) -> some View {
        switch key {
        case .op(.divide): symbol("divide", font)
        case .op(.multiply): symbol("multiply", font)
        case .op(.subtract): symbol("minus", font)
        case .op(.add): symbol("plus", font)
        case .equals: symbol("equal", font)
        case .percent: symbol("percent", font * 0.9)
        case .sign: symbol("plus.forwardslash.minus", font * 0.9)
        case .clear: Text(model.engine.clearsEntryOnly ? "C" : "AC").font(.system(size: font * 0.95, weight: .medium))
        default:
            Text(title(key))
                .font(.system(size: font, weight: .regular))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
    }

    private func symbol(_ name: String, _ font: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: font * 0.88, weight: .semibold))
    }

    private func title(_ key: CalcKey) -> String {
        switch key {
        case .digit(let d): return "\(d)"
        case .point: return Locale.current.decimalSeparator ?? "."
        case .openBracket: return "("
        case .closeBracket: return ")"
        case .memoryClear: return "mc"
        case .memoryAdd: return "m+"
        case .memorySubtract: return "m-"
        case .memoryRecall: return "mr"
        case .second: return "2ⁿᵈ"
        case .degrees: return model.engine.usesDegrees ? "Rad" : "Deg"
        case .pi: return "π"
        case .e: return "e"
        case .random: return "Rand"
        case .op(.power): return "xʸ"
        case .op(.reversePower): return "yˣ"
        case .op(.root): return "ʸ√x"
        case .op(.logBase): return "logᵧ"
        case .op(.exponent): return "EE"
        case .fn(let f): return title(f)
        default: return ""
        }
    }

    private func title(_ f: CalculatorEngine.Function) -> String {
        switch f {
        case .square: return "x²"
        case .cube: return "x³"
        case .exp: return "eˣ"
        case .tenPower: return "10ˣ"
        case .twoPower: return "2ˣ"
        case .reciprocal: return "1/x"
        case .squareRoot: return "²√x"
        case .cubeRoot: return "³√x"
        case .ln: return "ln"
        case .log10: return "log₁₀"
        case .log2: return "log₂"
        case .factorial: return "x!"
        case .sin: return "sin"
        case .cos: return "cos"
        case .tan: return "tan"
        case .asin: return "sin⁻¹"
        case .acos: return "cos⁻¹"
        case .atan: return "tan⁻¹"
        case .sinh: return "sinh"
        case .cosh: return "cosh"
        case .tanh: return "tanh"
        case .asinh: return "sinh⁻¹"
        case .acosh: return "cosh⁻¹"
        case .atanh: return "tanh⁻¹"
        }
    }

    private func accessibilityName(_ key: CalcKey) -> String {
        switch key {
        case .op(.divide): return "divide"
        case .op(.multiply): return "multiply"
        case .op(.subtract): return "subtract"
        case .op(.add): return "add"
        case .equals: return "equals"
        case .percent: return "percent"
        case .sign: return "plus minus"
        case .clear: return "clear"
        case .point: return "point"
        default: return title(key)
        }
    }
}

private struct CalcButtonStyle: ButtonStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Capsule().fill(color))
            .overlay(Capsule().fill(.white.opacity(configuration.isPressed ? 0.3 : 0)))
            .contentShape(Capsule())
            .animation(configuration.isPressed ? nil : .easeOut(duration: 0.35), value: configuration.isPressed)
    }
}

import Foundation
import SwiftUI

// =========================================================================
// Binary wire protocol matching `package/protocol.hirsel` byte-for-byte.
// =========================================================================

enum HirselAlign: UInt8 {
    case leading = 0
    case center = 1
    case trailing = 2

    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var vertical: VerticalAlignment {
        switch self {
        case .leading: return .top
        case .center: return .center
        case .trailing: return .bottom
        }
    }

    var textAlignment: TextAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

enum HirselFontStyle: UInt8 {
    case body = 0
    case largeTitle = 1
    case title = 2
    case title2 = 3
    case headline = 4
    case subheadline = 5
    case callout = 6
    case caption = 7
    case footnote = 8
    case monospaced = 9
    case heroNumber = 10

    var swiftFont: Font {
        switch self {
        case .body: return .body
        case .largeTitle: return .largeTitle
        case .title: return .title
        case .title2: return .title2
        case .headline: return .headline
        case .subheadline: return .subheadline
        case .callout: return .callout
        case .caption: return .caption
        case .footnote: return .footnote
        case .monospaced: return .system(.body, design: .monospaced)
        case .heroNumber: return .system(size: 64, weight: .bold, design: .rounded)
        }
    }
}

enum HirselButtonStyle: UInt8 {
    case `default` = 0
    case primary = 1
    case secondary = 2
    case destructive = 3
    case plain = 4
}

enum HirselHapticStyle: UInt8 {
    case light = 0
    case medium = 1
    case heavy = 2
    case success = 3
    case warning = 4
    case error = 5
    case selection = 6
}

struct HirselTabItem: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let content: HirselNode
}

indirect enum HirselNodeKind {
    case vstack(spacing: CGFloat, align: HirselAlign, children: [HirselNode])
    case hstack(spacing: CGFloat, align: HirselAlign, children: [HirselNode])
    case zstack(children: [HirselNode])
    case scrollView(children: [HirselNode])
    case text(content: String, font: HirselFontStyle, color: UInt32, bold: Bool, align: HirselAlign)
    case button(action: String, label: String, style: HirselButtonStyle, symbol: String, tint: UInt32)
    case textField(fieldId: String, placeholder: String, text: String, multiline: Bool)
    case spacer
    case divider
    case card(bg: UInt32, radius: CGFloat, padding: CGFloat, children: [HirselNode])
    case badge(text: String, bg: UInt32, fg: UInt32)
    case icon(symbol: String, size: CGFloat, color: UInt32)
    case tabView(tabId: String, selected: UInt32, tabs: [HirselTabItem])
    case navStack(title: String, children: [HirselNode])
    case listRow(rowId: String, deleteAction: String, children: [HirselNode])
    case toggle(toggleId: String, label: String, isOn: Bool)
    case empty
    case metalCanvas(
        canvasId: String,
        shader: UInt8,
        palette: UInt8,
        speed: Float,
        detail: Float,
        yaw: Float,
        pitch: Float,
        paused: Bool,
        height: CGFloat
    )
    case slider(sliderId: String, label: String, value: Float, minVal: Float, maxVal: Float)
}

struct HirselNode: Identifiable {
    let id: String
    let padH: CGFloat
    let padV: CGFloat
    let kind: HirselNodeKind
}

enum HirselCommand {
    case renderTree(HirselNode)
    case haptic(HirselHapticStyle)
    case dismissKeyboard
}

// MARK: - Binary Reader

struct BinaryReader {
    let data: UnsafeBufferPointer<UInt8>
    var offset: Int = 0

    mutating func readU8() -> UInt8? {
        guard offset < data.count else { return nil }
        let v = data[offset]
        offset += 1
        return v
    }

    mutating func readBool() -> Bool? {
        guard let v = readU8() else { return nil }
        return v != 0
    }

    mutating func readU32() -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1]) << 8
        let b2 = UInt32(data[offset + 2]) << 16
        let b3 = UInt32(data[offset + 3]) << 24
        offset += 4
        return b0 | b1 | b2 | b3
    }

    mutating func readF32() -> CGFloat? {
        guard let bits = readU32() else { return nil }
        return CGFloat(Float(bitPattern: bits))
    }

    mutating func readString() -> String? {
        guard let len = readU32() else { return nil }
        let count = Int(len)
        guard offset + count <= data.count else { return nil }
        let slice = UnsafeBufferPointer(start: data.baseAddress?.advanced(by: offset), count: count)
        offset += count
        return String(decoding: slice, as: UTF8.self)
    }

    mutating func readChildren() -> [HirselNode]? {
        guard let count = readU32() else { return nil }
        var nodes: [HirselNode] = []
        nodes.reserveCapacity(Int(count))
        for _ in 0..<count {
            guard let child = readNode() else { return nil }
            nodes.append(child)
        }
        return nodes
    }

    mutating func readNode() -> HirselNode? {
        guard let key = readString(),
              let padH = readF32(),
              let padV = readF32(),
              let tag = readU8() else { return nil }

        let kind: HirselNodeKind
        switch tag {
        case 1: // VStack
            guard let sp = readF32(),
                  let al = readU8().flatMap(HirselAlign.init(rawValue:)),
                  let ch = readChildren() else { return nil }
            kind = .vstack(spacing: sp, align: al, children: ch)
        case 2: // HStack
            guard let sp = readF32(),
                  let al = readU8().flatMap(HirselAlign.init(rawValue:)),
                  let ch = readChildren() else { return nil }
            kind = .hstack(spacing: sp, align: al, children: ch)
        case 3: // ZStack
            guard let ch = readChildren() else { return nil }
            kind = .zstack(children: ch)
        case 4: // ScrollView
            guard let ch = readChildren() else { return nil }
            kind = .scrollView(children: ch)
        case 5: // Text
            guard let content = readString(),
                  let font = readU8().flatMap(HirselFontStyle.init(rawValue:)),
                  let color = readU32(),
                  let bold = readBool(),
                  let align = readU8().flatMap(HirselAlign.init(rawValue:)) else { return nil }
            kind = .text(content: content, font: font, color: color, bold: bold, align: align)
        case 6: // Button
            guard let action = readString(),
                  let label = readString(),
                  let style = readU8().flatMap(HirselButtonStyle.init(rawValue:)),
                  let symbol = readString(),
                  let tint = readU32() else { return nil }
            kind = .button(action: action, label: label, style: style, symbol: symbol, tint: tint)
        case 7: // TextField
            guard let fid = readString(),
                  let ph = readString(),
                  let txt = readString(),
                  let ml = readBool() else { return nil }
            kind = .textField(fieldId: fid, placeholder: ph, text: txt, multiline: ml)
        case 8:
            kind = .spacer
        case 9:
            kind = .divider
        case 10: // Card
            guard let bg = readU32(),
                  let rad = readF32(),
                  let pad = readF32(),
                  let ch = readChildren() else { return nil }
            kind = .card(bg: bg, radius: rad, padding: pad, children: ch)
        case 11: // Badge
            guard let txt = readString(),
                  let bg = readU32(),
                  let fg = readU32() else { return nil }
            kind = .badge(text: txt, bg: bg, fg: fg)
        case 12: // Icon
            guard let sym = readString(),
                  let sz = readF32(),
                  let col = readU32() else { return nil }
            kind = .icon(symbol: sym, size: sz, color: col)
        case 13: // TabView
            guard let tid = readString(),
                  let sel = readU32(),
                  let count = readU32() else { return nil }
            var tabs: [HirselTabItem] = []
            tabs.reserveCapacity(Int(count))
            for i in 0..<count {
                guard let title = readString(),
                      let sym = readString(),
                      let content = readNode() else { return nil }
                tabs.append(HirselTabItem(id: "\(tid)-\(i)", title: title, symbol: sym, content: content))
            }
            kind = .tabView(tabId: tid, selected: sel, tabs: tabs)
        case 14: // NavStack
            guard let title = readString(),
                  let ch = readChildren() else { return nil }
            kind = .navStack(title: title, children: ch)
        case 15: // ListRow
            guard let rid = readString(),
                  let del = readString(),
                  let ch = readChildren() else { return nil }
            kind = .listRow(rowId: rid, deleteAction: del, children: ch)
        case 16: // Toggle
            guard let tid = readString(),
                  let lbl = readString(),
                  let on = readBool() else { return nil }
            kind = .toggle(toggleId: tid, label: lbl, isOn: on)
        case 17:
            kind = .empty
        case 18: // MetalCanvas
            guard let cid = readString(),
                  let sh = readU8(),
                  let pal = readU8(),
                  let spd = readF32(),
                  let det = readF32(),
                  let yw = readF32(),
                  let pt = readF32(),
                  let paused = readBool(),
                  let h = readF32() else { return nil }
            kind = .metalCanvas(
                canvasId: cid,
                shader: sh,
                palette: pal,
                speed: Float(spd),
                detail: Float(det),
                yaw: Float(yw),
                pitch: Float(pt),
                paused: paused,
                height: h
            )
        case 19: // Slider
            guard let sid = readString(),
                  let lbl = readString(),
                  let val = readF32(),
                  let mn = readF32(),
                  let mx = readF32() else { return nil }
            kind = .slider(
                sliderId: sid,
                label: lbl,
                value: Float(val),
                minVal: Float(mn),
                maxVal: Float(mx)
            )
        default:
            return nil
        }

        return HirselNode(id: key, padH: padH, padV: padV, kind: kind)
    }

    mutating func readCommand() -> HirselCommand? {
        guard let op = readU8() else { return nil }
        switch op {
        case 1:
            guard let root = readNode() else { return nil }
            return .renderTree(root)
        case 2:
            guard let style = readU8().flatMap(HirselHapticStyle.init(rawValue:)) else { return nil }
            return .haptic(style)
        case 3:
            return .dismissKeyboard
        default:
            return nil
        }
    }
}

// MARK: - Event Encoder

enum HirselEvents {
    private static func appendU32(_ out: inout [UInt8], _ value: UInt32) {
        out.append(UInt8(value & 0xFF))
        out.append(UInt8((value >> 8) & 0xFF))
        out.append(UInt8((value >> 16) & 0xFF))
        out.append(UInt8((value >> 24) & 0xFF))
    }

    private static func appendString(_ out: inout [UInt8], _ text: String) {
        let utf8 = Array(text.utf8)
        appendU32(&out, UInt32(utf8.count))
        out.append(contentsOf: utf8)
    }

    private static func push(_ bytes: [UInt8]) {
        bytes.withUnsafeBufferPointer { buf in
            _ = hios_host_push_event(buf.baseAddress, UInt64(buf.count))
        }
    }

    static func sendTap(_ action: String) {
        var out: [UInt8] = [1]
        appendString(&out, action)
        push(out)
    }

    static func sendTextChanged(fieldId: String, text: String) {
        var out: [UInt8] = [2]
        appendString(&out, fieldId)
        appendString(&out, text)
        push(out)
    }

    static func sendTextSubmit(fieldId: String, text: String) {
        var out: [UInt8] = [3]
        appendString(&out, fieldId)
        appendString(&out, text)
        push(out)
    }

    static func sendToggleChanged(toggleId: String, isOn: Bool) {
        var out: [UInt8] = [4]
        appendString(&out, toggleId)
        out.append(isOn ? 1 : 0)
        push(out)
    }

    static func sendTabSelected(tabId: String, index: UInt32) {
        var out: [UInt8] = [5]
        appendString(&out, tabId)
        appendU32(&out, index)
        push(out)
    }

    static func sendLifecycle(_ phase: UInt8) {
        push([6, phase])
    }

    static func sendSliderChanged(sliderId: String, value: Float) {
        var out: [UInt8] = [8]
        appendString(&out, sliderId)
        appendU32(&out, value.bitPattern)
        push(out)
    }

    static func sendCanvasDrag(canvasId: String, dx: Float, dy: Float) {
        var out: [UInt8] = [9]
        appendString(&out, canvasId)
        appendU32(&out, dx.bitPattern)
        appendU32(&out, dy.bitPattern)
        push(out)
    }
}

// MARK: - Adaptive Color Resolver

extension Color {
    static func hirsel(_ code: UInt32) -> Color {
        switch code {
        case 0: return .primary
        case 1: return .secondary
        case 2: return .accentColor
        case 3: return Color(.secondarySystemGroupedBackground)
        default:
            let r = Double((code >> 24) & 0xFF) / 255.0
            let g = Double((code >> 16) & 0xFF) / 255.0
            let b = Double((code >> 8) & 0xFF) / 255.0
            let a = Double(code & 0xFF) / 255.0
            return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
        }
    }
}

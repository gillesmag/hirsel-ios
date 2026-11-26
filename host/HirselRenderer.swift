import SwiftUI
import UIKit

@MainActor
final class HirselStore: ObservableObject {
    static let shared = HirselStore()

    @Published var root: HirselNode? = nil
    // Local text field mirror prevents cursor jumps while Hirsel processes edits asynchronously.
    var fieldDrafts: [String: String] = [:]

    func drainCommands() {
        var ptr: UnsafeMutablePointer<UInt8>? = nil
        var len: UInt64 = 0
        while hios_host_pop_command(&ptr, &len) != 0 {
            defer {
                if let p = ptr {
                    hios_host_free_buffer(p)
                }
                ptr = nil
                len = 0
            }
            guard let p = ptr, len > 0 else { continue }
            var reader = BinaryReader(data: UnsafeBufferPointer(start: p, count: Int(len)))
            if let cmd = reader.readCommand() {
                apply(cmd)
            }
        }
    }

    private func apply(_ cmd: HirselCommand) {
        switch cmd {
        case .renderTree(let node):
            self.root = node
        case .haptic(let style):
            triggerHaptic(style)
        case .dismissKeyboard:
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil, from: nil, for: nil
            )
        }
    }

    private func triggerHaptic(_ style: HirselHapticStyle) {
        switch style {
        case .light:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .medium:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .heavy:
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .selection:
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }
}

struct HirselRootView: View {
    @ObservedObject var store = HirselStore.shared

    var body: some View {
        Group {
            if let root = store.root {
                HirselNodeView(node: root)
            } else {
                ProgressView("Starting Hirsel…")
                    .controlSize(.large)
            }
        }
    }
}

struct HirselNodeView: View {
    let node: HirselNode

    var body: some View {
        switch node.kind {
        case .scrollView(let children):
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(children) { child in
                        HirselNodeView(node: child)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, node.padH)
                .padding(.vertical, node.padV)
            }
            .background(Color(.systemGroupedBackground))
        default:
            coreBody
                .padding(.horizontal, node.padH)
                .padding(.vertical, node.padV)
        }
    }

    @ViewBuilder
    private var coreBody: some View {
        switch node.kind {
        case .vstack(let spacing, let align, let children):
            VStack(alignment: align.horizontal, spacing: spacing) {
                ForEach(children) { child in
                    HirselNodeView(node: child)
                }
            }
            .frame(
                maxWidth: align == .center ? .infinity : nil,
                alignment: align == .center ? .center : (align == .trailing ? .trailing : .leading)
            )

        case .hstack(let spacing, let align, let children):
            HStack(alignment: align.vertical, spacing: spacing) {
                ForEach(children) { child in
                    HirselNodeView(node: child)
                }
            }

        case .zstack(let children):
            ZStack {
                ForEach(children) { child in
                    HirselNodeView(node: child)
                }
            }

        case .scrollView:
            EmptyView()

        case .text(let content, let font, let color, let bold, let align):
            Text(content)
                .font(font.swiftFont)
                .fontWeight(bold ? .bold : nil)
                .foregroundStyle(Color.hirsel(color))
                .multilineTextAlignment(align.textAlignment)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(node.id)

        case .button(let action, let label, let style, let symbol, let tint):
            HirselButtonView(
                action: action,
                label: label,
                style: style,
                symbol: symbol,
                tint: tint
            )

        case .textField(let fieldId, let placeholder, let text, let multiline):
            HirselTextFieldView(
                fieldId: fieldId,
                placeholder: placeholder,
                serverText: text,
                multiline: multiline
            )

        case .spacer:
            Spacer(minLength: 0)

        case .divider:
            Divider()

        case .card(let bg, let radius, let padding, let children):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(children) { child in
                    HirselNodeView(node: child)
                }
            }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.hirsel(bg))
            )
            .shadow(color: Color.black.opacity(0.06), radius: 8, x: 0, y: 2)

        case .badge(let text, let bg, let fg):
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(Color.hirsel(fg))
                .background(Capsule().fill(Color.hirsel(bg)))

        case .icon(let symbol, let size, let color):
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Color.hirsel(color))

        case .tabView(let tabId, let selected, let tabs):
            HirselTabView(tabId: tabId, selected: selected, tabs: tabs)

        case .navStack(let title, let children):
            NavigationStack {
                Group {
                    if children.count == 1, let first = children.first {
                        HirselNodeView(node: first)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(children) { child in
                                HirselNodeView(node: child)
                            }
                        }
                    }
                }
                .navigationTitle(title)
            }

        case .listRow(_, let deleteAction, let children):
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(children) { child in
                        HirselNodeView(node: child)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !deleteAction.isEmpty {
                    Button(role: .destructive) {
                        HirselEvents.sendTap(deleteAction)
                    } label: {
                        Image(systemName: "trash")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.red)
                            .padding(8)
                            .background(Circle().fill(Color.red.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 1)

        case .toggle(let toggleId, let label, let isOn):
            Toggle(label, isOn: Binding(
                get: { isOn },
                set: { HirselEvents.sendToggleChanged(toggleId: toggleId, isOn: $0) }
            ))

        case .empty:
            EmptyView()

        case .metalCanvas(let cid, let sh, let pal, let spd, let det, let yw, let pt, let paused, let h):
            HirselMetalView(config: HirselMetalConfig(
                canvasId: cid,
                shader: sh,
                palette: pal,
                speed: spd,
                detail: det,
                yaw: yw,
                pitch: pt,
                paused: paused
            ))
            .frame(maxWidth: .infinity)
            .frame(height: h > 0 ? h : 320)
            .shadow(color: Color.black.opacity(0.18), radius: 14, x: 0, y: 6)

        case .slider(let sid, let label, let value, let minVal, let maxVal):
            HirselSliderView(
                sliderId: sid,
                label: label,
                serverValue: Double(value),
                minVal: Double(minVal),
                maxVal: Double(maxVal)
            )
        }
    }
}

private struct HirselButtonView: View {
    let action: String
    let label: String
    let style: HirselButtonStyle
    let symbol: String
    let tint: UInt32

    @ViewBuilder
    private var labelView: some View {
        HStack(spacing: 5) {
            if !symbol.isEmpty {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
            }
            if !label.isEmpty {
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        let tintColor: Color? = tint == 0 ? nil : Color.hirsel(tint)
        switch style {
        case .primary:
            Button {
                HirselEvents.sendTap(action)
            } label: {
                labelView.frame(minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .tint(tintColor ?? .accentColor)
        case .secondary:
            Button {
                HirselEvents.sendTap(action)
            } label: {
                labelView.frame(minHeight: 28)
            }
            .buttonStyle(.bordered)
            .tint(tintColor ?? .accentColor)
        case .destructive:
            Button(role: .destructive) {
                HirselEvents.sendTap(action)
            } label: {
                labelView.frame(minHeight: 28)
            }
            .buttonStyle(.bordered)
        case .plain:
            Button {
                HirselEvents.sendTap(action)
            } label: {
                labelView
            }
            .buttonStyle(.plain)
            .foregroundStyle(tintColor ?? .accentColor)
        case .default:
            Button {
                HirselEvents.sendTap(action)
            } label: {
                labelView
            }
            .tint(tintColor)
        }
    }
}

private struct HirselTextFieldView: View {
    let fieldId: String
    let placeholder: String
    let serverText: String
    let multiline: Bool

    @State private var localText: String = ""
    @State private var initialized: Bool = false

    var body: some View {
        Group {
            if multiline {
                TextField(placeholder, text: binding, axis: .vertical)
                    .lineLimit(3...6)
            } else {
                TextField(placeholder, text: binding)
                    .submitLabel(.done)
                    .onSubmit {
                        HirselEvents.sendTextSubmit(fieldId: fieldId, text: localText)
                    }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.tertiarySystemGroupedBackground))
        )
        .onAppear {
            if !initialized {
                localText = serverText
                initialized = true
            }
        }
        .onChange(of: serverText) { _, newValue in
            if newValue != localText {
                localText = newValue
            }
        }
    }

    private var binding: Binding<String> {
        Binding(
            get: { initialized ? localText : serverText },
            set: { newValue in
                localText = newValue
                HirselEvents.sendTextChanged(fieldId: fieldId, text: newValue)
            }
        )
    }
}

private struct HirselTabView: View {
    let tabId: String
    let selected: UInt32
    let tabs: [HirselTabItem]

    var body: some View {
        TabView(selection: Binding(
            get: { Int(selected) },
            set: { newIdx in
                HirselEvents.sendTabSelected(tabId: tabId, index: UInt32(newIdx))
            }
        )) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { idx, item in
                HirselNodeView(node: item.content)
                    .tabItem {
                        Label(item.title, systemImage: item.symbol)
                    }
                    .tag(idx)
            }
        }
    }
}

private struct HirselSliderView: View {
    let sliderId: String
    let label: String
    let serverValue: Double
    let minVal: Double
    let maxVal: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(String(format: "%.2f", serverValue))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { serverValue },
                    set: { HirselEvents.sendSliderChanged(sliderId: sliderId, value: Float($0)) }
                ),
                in: minVal...maxVal
            )
        }
    }
}

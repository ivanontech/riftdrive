import SwiftUI

// How Setup looks. Standard Mac controls only: a grouped form, system symbols, system colours.
// It shows one `SetupScreen` and reports clicks. It decides nothing and asks macOS for nothing.

struct SetupScreen: Equatable {
    struct Row: Equatable, Identifiable { var ability: Ability, state: String, tone: SetupPage.Tone; var id: Int { ability.rawValue } }
    var step = SetupStep.list, walking = false, finished = false, busy = false
    var page = SetupPage(title: ""), rows: [Row] = [], stopKeys: String?
    var position = 0, total = 0
}
enum SetupTap { case main, other, skip, back, shortcuts, open(Ability), scope(Bool) }

@MainActor final class SetupState: ObservableObject {
    @Published var screen = SetupScreen()
    var tap: (SetupTap) -> Void = { _ in }
}

extension Ability {
    var symbol: String { switch self { case .ask: return "bubble.left.and.bubble.right.fill"; case .gpt: return "circle.hexagongrid.fill"; case .talk: return "mic.fill"; case .see: return "macwindow"; case .act: return "cursorarrow.rays" } }
    var tint: Color { switch self { case .ask: return .indigo; case .gpt: return .green; case .talk: return .orange; case .see: return .teal; case .act: return .blue } }
}
extension SetupStep {
    var ability: Ability { switch self { case .list, .claude: return .ask; case .chatgpt: return .gpt; case .speech, .microphone: return .talk; case .see: return .see; case .act: return .act } }
    var symbol: String { self == .speech ? "waveform" : ability.symbol }
}

/// White symbol on a coloured tile, as in System Settings.
private struct Tile: View {
    let symbol: String, tint: Color, side: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.23, style: .continuous).fill(tint.gradient).frame(width: side, height: side)
            .overlay(Image(systemName: symbol).font(.system(size: side * 0.48, weight: .medium)).foregroundStyle(.white))
            .accessibilityHidden(true)
    }
}

/// The riftdrive mark, the same shape as the floating button.
private struct Mark: View {
    var body: some View {
        SwiftUI.Canvas { g, size in
            // The disc is 54 of the button's 72 points; here it fills the picture.
            g.withCGContext { c in let w = size.width * 72 / 54; c.translateBy(x: -w * 9 / 72, y: -w * 9 / 72); RiftWave.draw(in: c, size: w, mode: .idle, time: 0, level: 0, calm: true) }
        }.accessibilityHidden(true)
    }
}

private struct StateLabel: View {
    let text: String, tone: SetupPage.Tone
    var body: some View {
        HStack(spacing: 5) {
            if tone == .wait { ProgressView().controlSize(.small) }
            if tone == .good { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true) }
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }
}

struct SetupRoot: View {
    @ObservedObject var state: SetupState
    private var s: SetupScreen { state.screen }
    var body: some View {
        VStack(spacing: 0) {
            if s.step == .list { SetupList(s: s, tap: state.tap) } else { SetupDetail(s: s, tap: state.tap).id(s.step) }
            bar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    // No default button: a held Return key must never answer for the person.
    private var bar: some View {
        HStack(spacing: 10) {
            if !s.page.skip.isEmpty { Button(s.page.skip) { state.tap(.skip) } }
            Spacer()
            if !s.page.other.isEmpty { Button(s.page.other) { state.tap(.other) } }
            Button { state.tap(.main) } label: { Text(s.page.button).frame(minWidth: 72) }.buttonStyle(.borderedProminent).disabled(!s.page.enabled)
        }
        .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 16)
    }
}

private struct SetupList: View {
    let s: SetupScreen, tap: (SetupTap) -> Void
    var body: some View {
        VStack(spacing: 6) {
            Mark().frame(width: 56, height: 56).padding(.bottom, 4)
            Text(s.page.title).font(.title2.bold())
            Text("Turn on what you want. Everything is optional.").foregroundStyle(.secondary)
        }.padding(.top, 8)
        Form {
            Section {
                ForEach(s.rows) { row in
                    let n = SetupModel.name(row.ability)
                    Button { tap(.open(row.ability)) } label: {
                        HStack(spacing: 11) {
                            Tile(symbol: row.ability.symbol, tint: row.ability.tint, side: 28)
                            VStack(alignment: .leading, spacing: 1) { Text(n.title); Text(n.detail).font(.subheadline).foregroundStyle(.secondary) }
                            Spacer(minLength: 12)
                            StateLabel(text: row.state, tone: row.tone).font(.subheadline)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityElement(children: .combine)
                }
            }
            Section {
                LabeledContent {
                    HStack(spacing: 10) { Text(s.stopKeys ?? "Not working").foregroundStyle(s.stopKeys == nil ? Color.primary : .secondary); Button("Change…") { tap(.shortcuts) } }
                } label: { Text("Stop from any app") }
            } footer: { Text(s.page.help).frame(maxWidth: .infinity, alignment: .leading) }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
    }
}

/// What to press in System Settings, with macOS's own button names. A picture of them, not working buttons.
private struct SettingsSteps: View {
    let list: String, steps: [SetupPage.Step]
    private func chip(_ s: String, strong: Bool) -> some View {
        Text(s).font(.callout.weight(.medium)).foregroundStyle(strong ? Color.white : .secondary).padding(.horizontal, 10).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(strong ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary)))
    }
    var body: some View {
        LabeledContent("In System Settings") { Text(list).multilineTextAlignment(.trailing) }
        ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(i + 1)").font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(.secondary).frame(width: 14)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) { Text(step.text).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 8); if !step.press.isEmpty { chip(step.press, strong: true) } }
                }
            }.accessibilityElement(children: .ignore)
             .accessibilityLabel("Step \(i + 1). \(step.text) \(step.press).")
        }
    }
}

private struct Choice: View {
    let title: String, detail: String, on: Bool, pick: () -> Void
    var body: some View {
        Button(action: pick) {
            HStack(spacing: 11) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Color.accentColor : .secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) { Text(title).fontWeight(.medium); Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct SetupDetail: View {
    let s: SetupScreen, tap: (SetupTap) -> Void
    private struct Line: Identifiable { var id: Int, number: String?, text: String }
    /// "1. Do this" becomes a numbered step.
    private var lines: [Line] {
        s.page.help.split(separator: "\n").enumerated().map { i, raw in
            let p = raw.split(separator: " ", maxSplits: 1)
            if p.count == 2, p[0].hasSuffix("."), let n = Int(p[0].dropLast()) { return Line(id: i, number: "\(n)", text: String(p[1])) }
            return Line(id: i, number: nil, text: String(raw))
        }
    }
    var body: some View {
        HStack {
            Button { tap(.back) } label: { Label("Setup", systemImage: "chevron.left") }.buttonStyle(.borderless).disabled(s.busy)
            Spacer()
            if s.walking { Text("\(s.position) of \(s.total)").font(.subheadline).foregroundStyle(.secondary).accessibilityLabel("Step \(s.position) of \(s.total)") }
        }.padding(.horizontal, 20)
        VStack(spacing: 6) {
            Tile(symbol: s.step.symbol, tint: s.step.ability.tint, side: 52).padding(.bottom, 4)
            Text(s.page.title).font(.title2.bold())
            Text(s.page.gives).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 36).padding(.top, 2)
        Form {
            Section {
                if let whole = s.page.whole {
                    Choice(title: "Your whole Mac", detail: "Full mouse and keyboard, in every app.", on: whole) { tap(.scope(true)) }
                    Choice(title: "Only apps you pick", detail: "Buttons, typing, keys and menus in those apps. No dragging, scrolling or pointer moves.", on: !whole) { tap(.scope(false)) }
                }
                LabeledContent("Status") { StateLabel(text: s.page.state, tone: s.page.tone) }
                if !s.page.steps.isEmpty { SettingsSteps(list: s.page.list, steps: s.page.steps) }
                ForEach(lines) { l in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        if let n = l.number { Text(n).font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(.white).frame(width: 19, height: 19).background(Circle().fill(Color.accentColor)) }
                        Text(l.text).foregroundStyle(l.number == nil ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
                    }.accessibilityElement(children: .combine)
                }
            }
            Section { Label { Text(s.page.limits).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "hand.raised.fill").foregroundStyle(.blue) } } header: { Text("Privacy") }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
    }
}

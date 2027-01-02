// Mac 设置窗口与 iPhone 主应用共用。引用、写入与撤销由模型负责，页面只展示实际结果。
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

private struct ChatStyle {
    let dark: Bool
    #if os(iOS)
    let mobile = true
    #else
    let mobile = false
    #endif

    private func color(_ light: UInt32, _ night: UInt32) -> Color {
        let c = dark ? night : light
        return Color(.sRGB, red: Double(c >> 16) / 255, green: Double((c >> 8) & 255) / 255,
                     blue: Double(c & 255) / 255, opacity: 1)
    }

    var background: Color { color(0xffffff, 0x121317) }
    var paper: Color { color(0xf4f5f8, 0x0a0b0e) }
    var tile: Color { color(0xffffff, 0x1b1d23) }
    var ink: Color { color(0x171922, 0xf6f6fb) }
    var muted: Color { color(0x686b77, 0xacafbb) }
    var rule: Color { color(0xe7e8ed, 0x2f313a) }
    var bubble: Color { color(0xf1f2f5, 0x25262d) }
    // 与默认键盘的 AI 键统一。小字号文字使用较深的同色系。
    var spark: Color { color(0x6b5ce0, 0xb3a6fa) }
    var accent: Color { color(0x5647be, 0xc2baff) }
    var tint: Color { color(0xf2f1fd, 0x29263e) }
    var success: Color { color(0x167953, 0x65d7ad) }
    var warning: Color { color(0xad4823, 0xffb28e) }
    var primaryFill: Color { color(0x6b5ce0, 0x695ada) }
    var destructiveFill: Color { color(0xb54420, 0xc74d28) }
    var buttonSize: CGFloat { mobile ? 44 : 36 }
    var body: Font { mobile ? .callout : .system(size: 14) }
    var caption: Font { mobile ? .footnote : .system(size: 12) }
    var label: Font { mobile ? .subheadline : .system(size: 13) }

    func sparkles(_ size: CGFloat) -> some View {
        Image(systemName: "sparkles")
            .font(.system(size: size, weight: .medium)).foregroundStyle(spark).accessibilityHidden(true)
    }
}

@MainActor
struct NBChatView: View {
    @ObservedObject var model: NBChatModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sources: NBChatMessage?
    @State private var clearing = false
    @State private var copied: UUID?
    @State private var awayFromEnd = false
    @State private var hoveredExample: String?
    @State private var hoveredMore = false
    #if os(iOS)
    @FocusState private var focused: Bool
    #else
    @State private var focused = false
    @State private var focusRequest = 0
    #endif

    private var style: ChatStyle { ChatStyle(dark: scheme == .dark) }
    private var hasText: Bool { !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var empty: Bool { model.messages.isEmpty && !model.busy }
    private var welcome: Bool { empty && model.quote == nil }
    private var hasInlinePending: Bool { model.messages.contains(where: \.pendingConfirm) }

    var body: some View {
        GeometryReader { viewport in
            let compact = viewport.size.width < 370
            let short = viewport.size.height < 315
            let edge: CGFloat = compact ? 12 : (style.mobile ? 18 : 24)
            VStack(spacing: 0) {
                if model.showingMemory {
                    memoryHeader.padding(.horizontal, edge)
                    memoryList(edge: edge)
                } else {
                    // 横屏键盘升起后让顶部信息随对话滚动，给输入区与回复留出空间。
                    if !short { chatHeader.padding(.horizontal, edge) }
                    conversation(edge: edge, includeHeader: short)
                    composer(compact: compact, short: short)
                }
            }
            .foregroundStyle(style.ink)
            .font(style.body)
            .tint(style.accent)
            .buttonStyle(.plain)
            .background((model.showingMemory ? style.paper : style.background).ignoresSafeArea())
        }
        .onChange(of: model.quote) { _, item in
            if item != nil && !model.showingMemory { focusComposer() }
        }
        .sheet(item: $sources) { message in sourceSheet(message) }
        .alert("替换当前引用？", isPresented: Binding(
            get: { model.replacement != nil },
            // 仅由明确的按钮动作处理。系统先收起弹框时不能提前丢掉待替换项。
            set: { _ in }
        )) {
            Button("取消", role: .cancel) { model.resolveReplacement(false) }
            Button("替换引用") { model.resolveReplacement(true) }
        } message: {
            Text("草稿文字会保留，只有引用的内容会更换。")
        }
        .alert("清空对话？", isPresented: $clearing) {
            Button("取消", role: .cancel) {}
            Button("清空对话", role: .destructive) { model.clearChat() }
        } message: {
            Text("将删除这段对话，无法恢复。未发送的草稿和引用、记忆、输入习惯及听写记录都会保留。")
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { copied = nil }
        }
    }

    @ViewBuilder private var chatHeader: some View {
        ZStack {
            NBWaveMark(color: style.spark)
                .frame(width: 20, height: 17)
                .opacity(style.dark ? 0.26 : 0.20)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            HStack(spacing: 12) {
                Button(action: model.showMemory) {
                    Label("全部记忆", systemImage: "book")
                        .font(style.label).foregroundStyle(style.muted)
                        .frame(minHeight: style.buttonSize).contentShape(Rectangle())
                }
                Spacer(minLength: 0)
                if !model.messages.isEmpty {
                    Menu {
                        Button(role: .destructive) { clearing = true } label: {
                            Label("清空对话", systemImage: "trash")
                        }
                        .disabled(model.busy)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: style.mobile ? 16 : 15, weight: .medium))
                            .foregroundStyle(style.muted.opacity(hoveredMore ? 1 : 0.75))
                            .frame(width: style.mobile ? 36 : 32, height: style.mobile ? 36 : 30)
                            .background(hoveredMore ? style.bubble.opacity(0.75) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .frame(minWidth: style.buttonSize, minHeight: style.buttonSize)
                            .contentShape(Rectangle())
                    }
                    #if os(macOS)
                    .menuStyle(.button).buttonStyle(.plain)
                    .onHover { hoveredMore = $0 }
                    .help("对话选项")
                    #endif
                    .menuIndicator(.hidden)
                    .accessibilityLabel("对话选项")
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .frame(minHeight: style.mobile ? 59 : 56)
        .overlay(alignment: .bottom) { if !style.mobile { style.rule.frame(height: 1) } }
        if let warning = model.warning, !warning.isEmpty {
            warningBanner(warning)
        }
    }

    private func warningBanner(_ warning: String) -> some View {
        Button { model.open(.connection) } label: {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle")
                Text(warning).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text("查看").fontWeight(.medium)
                Image(systemName: "chevron.right").font(.caption)
            }
            .font(style.caption).foregroundStyle(style.accent)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(minHeight: style.buttonSize)
            .background(style.tint, in: RoundedRectangle(cornerRadius: 13))
        }
        .accessibilityHint("查看连接与权限")
    }

    // MARK: 对话

    private func conversation(edge: CGFloat, includeHeader: Bool) -> some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    if includeHeader { chatHeader.padding(.horizontal, edge) }
                    if empty {
                        emptyView(compact: style.mobile && viewport.size.height < 370)
                            .padding(.horizontal, edge)
                            .frame(minHeight: viewport.size.height)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(model.messages) { message in
                                messageRow(message)
                                    .padding(.top, message.user ? (style.mobile ? 15 : 17) : 11)
                            }
                            if model.busy {
                                HStack(spacing: 10) {
                                    style.sparkles(17)
                                    ProgressView().controlSize(.small)
                                    Text(model.busyText).font(style.caption).foregroundStyle(style.muted)
                                    Button("停止", action: model.cancel)
                                        .font(style.caption).foregroundStyle(style.accent)
                                        .frame(minHeight: style.buttonSize)
                                }
                                .padding(.top, 5)
                            }
                        }
                        .padding(.horizontal, edge)
                        .background {
                            GeometryReader { thread in
                                let end = thread.frame(in: .named("chat")).maxY
                                let above = end > viewport.size.height + 48
                                Color.clear.onChange(of: above, initial: true) { _, value in awayFromEnd = value }
                            }
                        }
                    }
                    if includeHeader { conversationActions.padding(.horizontal, edge) }
                    Color.clear.frame(height: empty ? 0 : 5).id("end")
                }
                .coordinateSpace(name: "chat")
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .bottomTrailing) {
                    if awayFromEnd && !empty {
                        Button { scrollToEnd(proxy) } label: {
                            Image(systemName: "arrow.down").font(.body.weight(.medium))
                                .frame(width: style.buttonSize, height: style.buttonSize)
                                .background(style.tile, in: Circle())
                                .overlay(Circle().stroke(style.rule)).shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                        }
                        .accessibilityLabel("回到最新消息").padding(.trailing, edge).padding(.bottom, 5)
                    }
                }
                .onAppear { if !empty && !awayFromEnd { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: model.messages.last?.id) { _, _ in
                    if model.messages.last?.user == true || !awayFromEnd { scrollToEnd(proxy) }
                }
                .onChange(of: viewport.size.height) { _, _ in
                    if !empty && !awayFromEnd { proxy.scrollTo("end", anchor: .bottom) }
                }
            }
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { proxy.scrollTo("end", anchor: .bottom) }
    }

    private func emptyView(compact: Bool) -> some View {
        VStack(spacing: 9) {
            if compact {
                style.sparkles(32)
            } else {
                HStack(spacing: 4) {
                    ForEach(Array([5, 10, 18, 10, 26, 42, 28, 16, 32, 48, 26, 11, 20, 10, 5].enumerated()), id: \.offset) { _, height in
                        SwiftUI.Capsule().fill(style.spark).frame(width: 4, height: CGFloat(height))
                    }
                }.padding(.bottom, 6).accessibilityHidden(true)
            }
            Text(welcome ? "想让我怎么写？" : "想怎么改？")
                .font(style.mobile ? .title3.weight(.semibold) : .system(size: 21, weight: .semibold))
            Text(welcome ? "告诉我常用的名字和写作习惯，下次听写我会记得。" : "发送后，引用的内容才会进入对话。")
                .font(style.label).foregroundStyle(style.muted).lineSpacing(4).frame(maxWidth: style.mobile ? 275 : 410)
            if welcome && !hasText {
                if style.mobile {
                    VStack(spacing: 8) { starters(compact: compact) }.padding(.top, compact ? 4 : 12)
                } else {
                    HStack(spacing: 10) { starters(compact: false) }.padding(.top, 16)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 20).frame(maxWidth: .infinity)
    }

    private func starters(compact: Bool) -> some View {
        ForEach(model.actions.filter { !compact || $0.id != "memoryExample" }) { action in
            Button { perform(action) } label: {
                HStack(spacing: 7) {
                    Image(systemName: action.id == "memoryExample" ? "book" : "pencil")
                        .font(.system(size: style.mobile ? 15 : 13, weight: .medium))
                        .foregroundStyle(style.accent)
                    Text(action.title).font(style.label)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(minHeight: style.buttonSize)
                .background(hoveredExample == action.id ? style.tint : style.paper, in: SwiftUI.Capsule())
                .contentShape(SwiftUI.Capsule())
            }
            .accessibilityHint("填入输入框，可继续编辑")
            #if os(macOS)
            .onHover { over in hoveredExample = over ? action.id : nil }
            .help("填入输入框，可继续编辑")
            #endif
        }
    }

    @ViewBuilder private func messageRow(_ message: NBChatMessage) -> some View {
        if message.user {
            HStack(spacing: 0) {
                Spacer(minLength: style.mobile ? 30 : 68)
                VStack(alignment: .leading, spacing: 6) {
                    if let reference = message.reference {
                        HStack(alignment: .top, spacing: 7) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(style.spark.opacity(0.45))
                                .frame(width: 2.5)
                            Text(reference)
                                .font(style.caption)
                                .lineLimit(2)
                                .foregroundStyle(style.muted)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(message.text).lineSpacing(3).textSelection(.enabled)
                        .accessibilityLabel("我，\(message.text)")
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(style.bubble, in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18,
                                                                    bottomTrailingRadius: 5, topTrailingRadius: 18))
                .contextMenu { Button("复制") { copy(message) } }
            }
        } else {
            HStack(alignment: .top, spacing: 9) {
                Group {
                    if message.error {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(style.warning)
                            .accessibilityLabel("操作失败")
                    } else {
                        style.sparkles(17)
                    }
                }
                .frame(width: 21, height: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(message.text).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityLabel("NB 输入法，\(message.text)")
                    verificationBadge(message)
                    if message.pendingConfirm {
                        pendingConfirmBar(message)
                    } else {
                        messageFooter(message)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func verificationBadge(_ message: NBChatMessage) -> some View {
        if let detail = message.verificationDetail {
            let tint = detail.passed ? style.success : style.warning
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: detail.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: style.mobile ? 12 : 11))
                    .foregroundStyle(tint)
                verificationContent(detail, isPreview: message.pendingConfirm)
                    .font(style.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(tint.opacity(style.dark ? 0.13 : 0.07), in: RoundedRectangle(cornerRadius: 9))
            .padding(.top, 7)
        } else if let verification = message.verification, !verification.isEmpty {
            let passed = !verification.hasPrefix("实测未改变") && !verification.hasPrefix("实测未生效")
            let tint = passed ? style.success : style.warning
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: style.mobile ? 12 : 11))
                    .foregroundStyle(tint)
                Text(verification)
                    .font(style.caption)
                    .foregroundStyle(tint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(tint.opacity(style.dark ? 0.13 : 0.07), in: RoundedRectangle(cornerRadius: 9))
            .padding(.top, 7)
        }
    }

    private func verificationContent(_ detail: NBChatVerification, isPreview: Bool) -> Text {
        if !detail.passed {
            let reason = detail.note.isEmpty ? "" : " · \(detail.note)"
            return Text("试跑未生效\(reason)").foregroundStyle(style.warning)
        }
        var attr = AttributedString(isPreview ? "预览  " : "试跑生效  ")
        attr.foregroundColor = style.success
        attr.inlinePresentationIntent = .stronglyEmphasized

        if !detail.fallbackText.isEmpty {
            var body = AttributedString(detail.fallbackText)
            body.foregroundColor = style.ink
            attr.append(body)
            return Text(attr)
        }
        if !detail.prefix.isEmpty {
            var pre = AttributedString(detail.prefix)
            pre.foregroundColor = style.muted
            attr.append(pre)
        }
        let trimmedRemoved = detail.removed.trimmingCharacters(in: .whitespaces)
        let displayRemoved = trimmedRemoved.isEmpty ? detail.removed : trimmedRemoved
        if !displayRemoved.isEmpty {
            if detail.removed.hasPrefix(" ") && !trimmedRemoved.isEmpty {
                var sp = AttributedString(" ")
                sp.foregroundColor = style.muted
                attr.append(sp)
            }
            var rem = AttributedString(displayRemoved)
            rem.foregroundColor = style.muted.opacity(0.85)
            rem.strikethroughStyle = .single
            attr.append(rem)
            attr.append(AttributedString(" "))
        }
        if !detail.inserted.isEmpty {
            var ins = AttributedString(detail.inserted)
            ins.foregroundColor = style.success
            ins.inlinePresentationIntent = .stronglyEmphasized
            attr.append(ins)
        }
        if !detail.suffix.isEmpty {
            var suf = AttributedString(detail.suffix)
            suf.foregroundColor = style.muted
            attr.append(suf)
        }
        return Text(attr)
    }

    private func pendingConfirmBar(_ message: NBChatMessage) -> some View {
        let destructive = message.pendingDestructive
        let height: CGFloat = style.mobile ? 38 : 30
        return HStack(spacing: 8) {
            Button(action: model.confirmPending) {
                HStack(spacing: 5) {
                    Image(systemName: destructive ? "trash" : "checkmark")
                        .font(.system(size: style.mobile ? 12 : 11, weight: .semibold))
                    Text(destructive ? "确认忘掉" : "确认记住")
                        .font(style.caption.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(minHeight: height)
                .background(destructive ? style.destructiveFill : style.primaryFill, in: SwiftUI.Capsule())
                .contentShape(SwiftUI.Capsule())
            }
            .disabled(model.busy)

            Button(action: model.declinePending) {
                Text(destructive ? "保留" : "暂不修改")
                    .font(style.caption.weight(.medium))
                    .foregroundStyle(style.muted)
                    .padding(.horizontal, 13)
                    .frame(minHeight: height)
                    .background(style.paper, in: SwiftUI.Capsule())
                    .overlay(SwiftUI.Capsule().stroke(style.rule, lineWidth: 1))
                    .contentShape(SwiftUI.Capsule())
            }
            .disabled(model.busy)
        }
        .padding(.top, 10)
    }

    private func messageFooter(_ message: NBChatMessage) -> some View {
        ChatWrap(spacing: 14) {
            if let status = message.status, !status.isEmpty {
                let tint = message.error ? style.warning : (message.canUndo ? style.success : style.muted)
                if message.canUndo {
                    Button(action: model.showMemory) {
                        Label(status, systemImage: "checkmark").foregroundStyle(tint)
                    }
                } else {
                    Text(status).foregroundStyle(tint)
                }
            }
            if message.canUndo {
                Button(action: model.undo) { Label("撤销", systemImage: "arrow.uturn.backward") }
                    .disabled(model.busy)
            }
            if !message.sources.isEmpty {
                Button { sources = message } label: {
                    Label("参考了 \(message.sources.count) 条记忆", systemImage: "book")
                }
            }
            if let route = message.route {
                Button { model.open(route) } label: {
                    HStack(spacing: 4) { Text(route.title); Image(systemName: "chevron.right").font(.caption2) }
                        .foregroundStyle(style.accent)
                }
            }
            Button { copy(message) } label: {
                let done = copied == message.id
                Label(done ? "已复制" : "复制", systemImage: done ? "checkmark" : "doc.on.doc")
            }
            .disabled(message.text.isEmpty)
        }
        .buttonStyle(ChatLinkStyle(height: style.mobile ? 44 : 32))
        .font(style.caption)
        .foregroundStyle(style.muted)
    }

    private func copy(_ message: NBChatMessage) {
        #if os(iOS)
        UIPasteboard.general.string = message.text
        #else
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(message.text, forType: .string) else {
            model.notice = "复制失败，请选中文字后复制。"
            return
        }
        #endif
        copied = message.id
    }

    private func sourceSheet(_ message: NBChatMessage) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text("这次参考的记忆").font(.headline)
                Spacer()
                Button { sources = nil } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(style.muted)
                        .frame(width: style.buttonSize, height: style.buttonSize)
                }
                .accessibilityLabel("关闭")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(message.sources.indices, id: \.self) { index in
                        if index > 0 { Divider() }
                        Text(message.sources[index]).textSelection(.enabled).lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
                    }
                }
            }
            Button("查看全部记忆") { sources = nil; model.showMemory() }
                .frame(minHeight: style.buttonSize).foregroundStyle(style.accent)
        }
        .font(style.body).buttonStyle(.plain).foregroundStyle(style.ink)
        .padding(18).background(style.background)
        #if os(iOS)
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        #else
        .frame(width: 390, height: 340)
        #endif
    }

    // MARK: 输入、引用与快捷回复

    private var conversationActions: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let notice = model.notice, !notice.isEmpty {
                HStack {
                    Text(notice).font(style.caption).foregroundStyle(style.warning)
                    Spacer(minLength: 0)
                    Button { model.notice = nil } label: {
                        Image(systemName: "xmark").font(.caption).frame(width: 32, height: 32)
                    }
                    .accessibilityLabel("关闭提示")
                }
                .padding(.horizontal, 8)
            }
            let visibleActions = hasInlinePending
                ? model.actions.filter { $0.id != "confirm" && $0.id != "decline" }
                : model.actions
            if !welcome && !model.busy && !hasText && !visibleActions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(visibleActions) { action in
                            let primary = action.id == visibleActions.first?.id
                            Button { perform(action) } label: {
                                Text(action.title).font(style.caption.weight(primary ? .medium : .regular))
                                    .foregroundStyle(action.destructive ? style.warning : (primary ? style.accent : style.ink))
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(primary ? style.tint : style.paper, in: SwiftUI.Capsule())
                                    .frame(minHeight: style.buttonSize).contentShape(Rectangle())
                            }
                        }
                    }
                }
            }
        }
    }

    private func composer(compact: Bool, short: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !short { conversationActions }
            let outline = RoundedRectangle(cornerRadius: style.mobile ? 23 : 17)
            VStack(spacing: 0) {
                if let quote = model.quote {
                    Button(action: model.removeQuote) {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                if !short {
                                    Text(quote.kind == .record ? "引用听写 · \(quote.detail)" : quote.title)
                                        .font(style.caption).foregroundStyle(style.muted).lineLimit(1)
                                }
                                Text(quote.text).lineLimit(short ? 1 : 3).font(style.caption).foregroundStyle(style.accent)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "xmark").font(.caption)
                        }
                        .padding(.vertical, 8).frame(minHeight: style.buttonSize)
                        .multilineTextAlignment(.leading).contentShape(Rectangle())
                    }
                    .accessibilityHint("移除引用，保留草稿")
                    .padding(.horizontal, 12)
                    Divider().padding(.horizontal, 12)
                }
                composeLine(short: short)
            }
            .padding(style.mobile ? 4 : 6)
            .background(style.tile, in: outline)
            .background(outline.fill(.black.opacity(style.dark ? 0.12 : 0.05)).shadow(radius: 5, y: 2))
            .overlay(outline.stroke(focused ? style.spark : style.muted.opacity(0.23)))
        }
        .padding(.horizontal, compact ? 10 : (style.mobile ? 14 : 20))
        .padding(.bottom, short ? 5 : (style.mobile ? 13 : 19))
    }

    private func composeLine(short: Bool) -> some View {
        let placeholder = model.quote == nil ? "给 NB 输入法发消息" : "告诉我怎么改"
        return HStack(alignment: .bottom, spacing: 4) {
            Menu {
                Button(action: model.showMemory) { Label("从全部记忆选择", systemImage: "book") }
                Button { model.open(.history) } label: { Label("从听写记录选择", systemImage: "clock") }
            } label: {
                Image(systemName: "plus").font(.system(size: style.mobile ? 19 : 16, weight: .medium))
                    .foregroundStyle(style.muted)
                    .frame(width: style.mobile ? 34 : 28, height: style.mobile ? 34 : 28)
                    .background(style.bubble, in: Circle())
                    .frame(width: style.buttonSize, height: style.buttonSize).contentShape(Rectangle())
            }
            #if os(macOS)
            .menuStyle(.button).buttonStyle(.plain)
            #endif
            .menuIndicator(.hidden)
            .frame(width: style.buttonSize, height: style.buttonSize)
            .accessibilityLabel("引用记忆或听写记录")
            #if os(macOS)
            .help("引用记忆或听写记录")
            #endif
            #if os(iOS)
            TextField(placeholder, text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain).font(.callout)
                .lineLimit(1...(short ? 2 : 5))
                .focused($focused)
                .padding(.vertical, 9).frame(minHeight: style.buttonSize)
            #else
            ChatTextEditor(text: $model.draft, focused: $focused, focusRequest: focusRequest,
                           placeholder: placeholder, submit: send)
                .frame(maxWidth: .infinity)
                .help("回车发送，Shift + 回车换行")
            #endif
            if hasText {
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: style.buttonSize - 4, height: style.buttonSize - 4)
                        .background(Color(red: 0.42, green: 0.36, blue: 0.88), in: Circle())
                        .frame(width: style.buttonSize, height: style.buttonSize)
                }
                .disabled(model.busy)
                .opacity(model.busy ? 0.4 : 1)
                .accessibilityLabel("发送")
            }
        }
        .padding(.trailing, hasText ? 0 : 10)
    }

    private func send() {
        guard hasText && !model.busy else { return }
        #if os(macOS)
        // 点箭头也不能在组字过程中抢先发送上一次提交的半句。
        if (NSApp.keyWindow?.firstResponder as? ChatTextEditor.Editor)?.hasMarkedText() == true { return }
        #endif
        model.send()
    }

    private func perform(_ action: NBChatAction) {
        model.perform(action)
        if hasText && !model.busy { focusComposer() }
    }

    private func focusComposer() {
        #if os(iOS)
        focused = true
        #else
        focusRequest += 1
        #endif
    }

    // MARK: 全部记忆

    private var memoryHeader: some View {
        ZStack {
            Text("全部记忆").font(style.mobile ? .headline : .system(size: 16, weight: .semibold))
            HStack {
                Button(action: model.showConversation) {
                    HStack(spacing: 4) { Image(systemName: "chevron.left"); Text("AI") }
                        .font(style.label).foregroundStyle(style.accent)
                        .frame(minWidth: 44, minHeight: style.buttonSize).contentShape(Rectangle())
                }
                .accessibilityLabel("回到 AI 对话")
                #if os(macOS)
                .keyboardShortcut(.cancelAction)
                #endif
                Spacer()
            }
        }
        .frame(minHeight: style.mobile ? 58 : 56)
    }

    private func memoryList(edge: CGFloat) -> some View {
        let facts = model.items.filter { $0.kind == .memory }
        let lexicon = model.items.filter { $0.kind == .lexicon }
        let habits = model.items.filter { $0.kind == .habit }
        let suggestions = model.items.filter { $0.kind == .suggestion }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if facts.isEmpty && lexicon.isEmpty && habits.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "book").font(.largeTitle).foregroundStyle(style.spark)
                        Text("还没有记忆").font(.headline)
                        Text("告诉我常用的词、替换规则或输入习惯，记住后就能在这里查看。")
                            .font(style.label).foregroundStyle(style.muted)
                        Button("回到对话", action: model.showConversation).foregroundStyle(style.accent)
                            .frame(minHeight: style.buttonSize)
                    }
                    .multilineTextAlignment(.center).padding(.vertical, 28).frame(maxWidth: .infinity)
                }
                memoryGroup("全局记忆", facts)
                memoryGroup("固定替换与热词", lexicon)
                memoryGroup("输入习惯", habits)
                memoryGroup("从最近改稿中发现", suggestions)
                if !facts.isEmpty || !lexicon.isEmpty || !habits.isEmpty {
                    Text(style.mobile ? "记忆与词库保存在这部 iPhone 上。轻点一条，在对话里修改。" : "记忆与词库保存在这台 Mac 上。点选一条，在对话里修改。")
                        .font(style.caption).foregroundStyle(style.muted)
                }
            }
            .padding(.horizontal, style.mobile ? edge : 28).padding(.top, style.mobile ? 8 : 18).padding(.bottom, 24)
        }
    }

    @ViewBuilder private func memoryGroup(_ title: String, _ items: [NBChatItem]) -> some View {
        if !items.isEmpty {
            Section {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        if item.id != items.first?.id { style.rule.frame(height: 0.5) }
                        Button { model.select(item) } label: {
                            HStack(spacing: 14) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.text).font(style.body).lineSpacing(3)
                                        .fixedSize(horizontal: false, vertical: true)
                                    let detail = memoryDetail(item)
                                    if !detail.isEmpty {
                                        Text(detail).font(style.caption).foregroundStyle(style.muted)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "quote.bubble").font(style.label)
                                    .foregroundStyle(style.accent).accessibilityHidden(true)
                            }
                            .padding(.vertical, 13).frame(minHeight: 52).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityHint("引用到对话，发送前不会修改记忆")
                    }
                }
                .padding(.horizontal, 14)
                .background(style.tile, in: RoundedRectangle(cornerRadius: style.mobile ? 17 : 10))
            } header: {
                Text(title).font(style.caption.weight(.medium)).foregroundStyle(style.muted)
                    .accessibilityAddTraits(.isHeader).padding(.bottom, -8)
            }
        }
    }

    private func memoryDetail(_ item: NBChatItem) -> String {
        switch item.kind {
        case .memory: return ["全局记忆", "个人记忆", "对话记忆"].contains(item.title) ? "" : item.title
        case .lexicon: return item.title + (item.detail.isEmpty ? "" : " · " + item.detail)
        case .habit:
            if item.id == NBChatSnapshot.periodKey { return item.title }
            return item.title == item.detail ? item.title : item.title + " · " + item.detail
        case .suggestion, .record: return item.detail
        }
    }
}

// 与 design/app-icon/nb-wave.svg 同源的四段音波 N 矢量标志，用于顶栏弱化品牌水印。
private struct NBWaveMark: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 452
            let sy = size.height / 390
            let bars: [(CGRect, Double)] = [
                (CGRect(x: 0, y: 0, width: 116, height: 390), 1.0),
                (CGRect(x: 136, y: 77, width: 80, height: 176), 0.58),
                (CGRect(x: 236, y: 173, width: 80, height: 176), 0.58),
                (CGRect(x: 336, y: 0, width: 116, height: 390), 1.0),
            ]
            for (rect, alpha) in bars {
                let scaled = CGRect(x: rect.minX * sx, y: rect.minY * sy,
                                    width: rect.width * sx, height: rect.height * sy)
                let radius = min(scaled.width, scaled.height) / 2
                ctx.fill(Path(roundedRect: scaled, cornerRadius: radius), with: .color(color.opacity(alpha)))
            }
        }
    }
}

// 把每一条来源、撤销和复制入口视为独立控件。窄屏或大字体时，整项换行。
private struct ChatWrap: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = layout(width: bounds.width, subviews: subviews)
        for (view, rect) in zip(subviews, rows.rects) {
            view.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(rect.size))
        }
    }

    private func layout(width: CGFloat?, subviews: Subviews) -> (size: CGSize, rects: [CGRect]) {
        let limit = width ?? .greatestFiniteMagnitude
        var rects: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, h: CGFloat = 0, start = 0
        func finishLine() {
            for i in start..<rects.count { rects[i].origin.y += (h - rects[i].height) / 2 }
            start = rects.count
        }
        for view in subviews {
            let size = view.sizeThatFits(.init(width: width, height: nil))
            if x > 0 && x + size.width > limit {
                finishLine()
                y += h
                x = 0
                h = 0
            }
            rects.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            h = max(h, size.height)
        }
        finishLine()
        return (CGSize(width: rects.map(\.maxX).max() ?? 0, height: y + h), rects)
    }
}

private struct ChatLinkStyle: ButtonStyle {
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(minHeight: height).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

#if os(macOS)
// 只在自己的编辑器里处理 Return。输入法有组字时，整次按键交给 AppKit 选词。
private struct ChatTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var focusRequest: Int
    var placeholder: String
    var submit: () -> Void

    final class Editor: NSTextView {
        var submit: (() -> Void)?
        var placeholder = "" { didSet { if oldValue != placeholder { needsDisplay = true } } }
        private let localUndo = UndoManager()
        override var undoManager: UndoManager? { localUndo }

        override func keyDown(with event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.shift, .command, .control, .option])
            if (event.keyCode == 36 || event.keyCode == 76), !hasMarkedText() {
                if modifiers.isEmpty {
                    if !event.isARepeat { submit?() }
                    return
                }
                if modifiers == .shift { insertNewline(nil); return }
            }
            super.keyDown(with: event)
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if string.isEmpty && !hasMarkedText() {
                (placeholder as NSString).draw(in: bounds.insetBy(dx: 1, dy: 9), withAttributes: [
                    .foregroundColor: NSColor.placeholderTextColor, .font: NSFont.systemFont(ofSize: 14)
                ])
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatTextEditor
        var request: Int

        init(_ parent: ChatTextEditor) {
            self.parent = parent
            request = parent.focusRequest
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? Editor, !editor.hasMarkedText(), parent.text != editor.string else { return }
            parent.text = editor.string
        }

        func textDidBeginEditing(_ notification: Notification) { parent.focused = true }
        func textDidEndEditing(_ notification: Notification) { parent.focused = false }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 220, height: 36))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let editor = Editor(frame: scroll.contentView.bounds)
        editor.drawsBackground = false
        editor.isRichText = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.minSize = NSSize(width: 0, height: 36)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.textContainerInset = NSSize(width: 0, height: 9)
        editor.textContainer?.lineFragmentPadding = 1
        editor.textContainer?.containerSize = NSSize(width: editor.bounds.width, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.font = .systemFont(ofSize: 14)
        editor.textColor = .labelColor
        editor.allowsUndo = true
        editor.delegate = context.coordinator
        editor.setAccessibilityLabel("给 NB 输入法发消息")
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        context.coordinator.parent = self
        editor.submit = submit
        editor.placeholder = placeholder
        if editor.string != text && !editor.hasMarkedText() {
            editor.string = text
            editor.undoManager?.removeAllActions()
            editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
        }
        guard focusRequest != context.coordinator.request else { return }
        context.coordinator.request = focusRequest
        DispatchQueue.main.async { [weak editor] in
            guard let editor, let window = editor.window, window.isKeyWindow, !editor.isHiddenOrHasHiddenAncestor else { return }
            window.makeFirstResponder(editor)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 2, width.isFinite else { return nil }
        let sample = (text.hasSuffix("\n") ? text + " " : text) as NSString
        let bounds = sample.boundingRect(with: NSSize(width: width - 2, height: 120),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading],
                                         attributes: [.font: NSFont.systemFont(ofSize: 14)])
        return CGSize(width: width, height: max(36, min(116, ceil(bounds.height) + 18)))
    }
}
#endif

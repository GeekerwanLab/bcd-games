// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// All controls in these short menus must exist before the first controller
/// press. A lazy List may otherwise lose A during a fast offscreen move.
struct DeckMenuSheet<Content:View>: View {
    let title:String
    let prefix:String
    let order:[String]
    var initial:String? = nil
    var done:String = "完成"
    @ViewBuilder let content:Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Text(verbatim:title).font(.headline)
                    .fixedSize(horizontal:false,vertical:true)
                    .frame(minHeight:44)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength:0)
                Button { dismiss() } label: {
                    Text(verbatim:done).font(.subheadline.bold())
                        .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                        .padding(.horizontal,14).padding(.vertical,type.isAccessibilitySize ? 6 : 0)
                        .frame(minWidth:44,minHeight:44)
                        .foregroundStyle(.white)
                        .background(DeckInk.inset,in:Capsule())
                        .contentShape(Rectangle())
                }.buttonStyle(DeckPress()).accessibilityIdentifier(prefix+"done")
            }
            .padding(.horizontal,18).padding(.top,14).padding(.bottom,6)
            ScrollView {
                VStack(alignment:.leading,spacing:18) { content }
                    .padding(.horizontal,18).padding(.top,8).padding(.bottom,14)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(DeckInk.base.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .modifier(DeckSheetKeys(prefix:prefix,initial:initial,order:order,done:done))
    }
}

/// Share focus, scrolling and escape behavior with prompts that have their
/// own layout. A prompt may need to stop its work before closing.
struct DeckSheetKeys: ViewModifier {
    let prefix:String
    let initial:String?
    let order:[String]
    var done:String = "完成"
    var onClose:(() -> Void)? = nil
    @EnvironmentObject private var focus:BCDFocus
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var owner=UUID()

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    func body(content:Content) -> some View {
        ScrollViewReader { reader in
            content
                .onScrollPhaseChange { _,phase in if phase == .interacting {focus.touched()} }
                .onChange(of:focus.focused) { _,id in
                    guard focus.controllerActive,let id,id.hasPrefix(prefix) else {return}
                    withAnimation(reduce ? nil : DeckInk.quick) {reader.scrollTo(id)}
                }
        }
        .coordinateSpace(name:BCDFocus.space)
        .accessibilityAction(.escape,close)
        .onAppear {
            focus.openLayer(prefix)
            register()
            focus.setHandlers([(.init(button:.a,title:"选择"),{}),
                               (.init(button:.b,title:done),close)])
        }
        .onChange(of:order) { _,_ in register() }
        .onDisappear {
            focus.removeNavigator(prefix,owner:owner)
            focus.closeLayer(prefix)
        }
    }

    private func register() {
        let ids=order.map {prefix+$0}
        if focus.ownsLayer(prefix), !ids.contains(focus.focused ?? "") {
            focus.focused=initial.flatMap { order.contains($0) ? prefix+$0 : nil } ?? ids.first
        }
        focus.setNavigator(prefix,owner:owner) { [weak focus] direction in
            guard let focus,focus.ownsLayer(prefix),let current=focus.focused,
                  let index=ids.firstIndex(of:current) else {return false}
            switch direction {
            case .up: if index>0 {focus.focused=ids[index-1]}
            case .down: if index+1<ids.count {focus.focused=ids[index+1]}
            case .left,.right: break
            }
            return true
        }
    }
}

struct DeckSheetGroup<Content:View>: View {
    var title:String? = nil
    @ViewBuilder let content:Content
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            if let title {
                Text(verbatim:title).font(.subheadline.bold()).foregroundStyle(DeckInk.muted)
                    .padding(.leading,8).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing:2) { content }
                .buttonStyle(SheetButton())
                .padding(6)
                .background(DeckInk.inset,in:RoundedRectangle(cornerRadius:16,style:.continuous))
        }
    }

    private struct SheetButton: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        func makeBody(configuration:Configuration) -> some View {
            configuration.label
                .fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,minHeight:46,alignment:.leading)
                .foregroundStyle(configuration.role == .destructive ? Color(red:1,green:0.58,blue:0.55) : Color.primary)
                .opacity(enabled ? 1 : 0.48)
                .contentShape(Rectangle())
                .background(.white.opacity(configuration.isPressed ? 0.13 : 0),in:RoundedRectangle(cornerRadius:10))
        }
    }
}

extension View {
    func deckFocus(_ key:String, enabled:Bool=true, action:@escaping () -> Void) -> some View {
        padding(.horizontal,12).frame(maxWidth:.infinity,minHeight:46,alignment:.leading)
            .contentShape(Rectangle())
            .bcdFocusable(key,enabled:enabled,cornerRadius:10,action:action).id(key)
            .accessibilityIdentifier(key)
    }
}

/// Keep the choices in view while long names and explanations scroll. All
/// callers retain their own confirmation rules, callbacks and focus layer.
struct BCDGameQuestionView: View {
    let question:BCDGameQuestion
    var prefix="game.ask."
    var answerAlternative:(() -> Void)? = nil
    let answer:(Bool) -> Void
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.bcdLayout) private var layout
    @EnvironmentObject private var focus:BCDFocus

    var body:some View {
        ZStack {
            Color.black.opacity(0.62).ignoresSafeArea().onTapGesture { answer(false) }.accessibilityHidden(true)
            GeometryReader { space in
                let short=space.size.height < 430
                let stack = !short && (type.isAccessibilitySize || question.alternative != nil)
                let choices=stack ? AnyLayout(VStackLayout(spacing:12)) : AnyLayout(HStackLayout(spacing:12))
                VStack(alignment:.leading,spacing:short ? 12 : 18) {
                    ViewThatFits(in:.vertical) {
                        explanation.fixedSize(horizontal:false,vertical:true)
                        ScrollView { explanation }.scrollBounceBehavior(.basedOnSize)
                    }
                    choices {
                        choice("取消",id:"no",role:.cancel) { answer(false) }
                        if let other=question.alternative,let alternate=answerAlternative {
                            choice(other,id:"alt",role:nil,action:alternate)
                        }
                        choice(question.confirm,id:"yes",role:question.destructive ? .destructive : nil) { answer(true) }
                    }
                    .fixedSize(horizontal:false,vertical:true)
                }
                .padding(short ? 16 : 20)
                .frame(maxWidth:short ? 550 : 460,alignment:.leading)
                .background(DeckInk.inset,in:RoundedRectangle(cornerRadius:24))
                .overlay(RoundedRectangle(cornerRadius:24).strokeBorder(.white.opacity(0.17)))
                .padding(short ? 10 : 16)
                .padding(.bottom,focus.controllerActive && layout != .phonePortrait ? 36 : 0)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { answer(false) }
            }
        }
    }

    private var explanation:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(question.title).font(.title3.bold()).foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            Text(question.message).font(.body).foregroundStyle(.white.opacity(0.88))
        }
        .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
    }

    private func choice(_ title:String,id:String,role:ButtonRole?,action:@escaping () -> Void) -> some View {
        // Both String initializers pass engine-supplied captions through
        // the same localization adapter used by the rest of the app.
        Group {
            if let role { Button(title,role:role,action:action) }
            else { Button(title,action:action) }
        }
        .buttonStyle(ChoiceStyle(primary:id=="yes" && role != .destructive))
        .bcdFocusable(prefix+id,cornerRadius:16,action:action)
    }

    private struct ChoiceStyle:ButtonStyle {
        let primary:Bool
        func makeBody(configuration:Configuration) -> some View {
            let fill=primary ? DeckInk.active : configuration.role == .destructive
                ? Color(red:0.72,green:0.13,blue:0.18) : Color.white.opacity(0.1)
            configuration.label.font(.headline).multilineTextAlignment(.center)
                .foregroundStyle(primary ? DeckInk.base : .white)
                .padding(.horizontal,10).padding(.vertical,8)
                .frame(maxWidth:.infinity,minHeight:50)
                .background(fill,in:RoundedRectangle(cornerRadius:16))
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.76 : 1)
        }
    }
}

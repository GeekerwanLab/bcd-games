// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct DeckFXPanel: View {
    typealias FX = BCDLocalFX
    let context: DeckFXSession
    @State private var draft: DeckFXDraft
    @State private var issue: String?
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dynamicTypeSize) private var type
    @FocusState private var field: String?
    private let layer="ideck.fx."

    init(context: DeckFXSession) {
        self.context=context
        var first=context.saved
        #if IDECK_PREVIEW
        if UserDefaults.standard.bool(forKey:"DeckFXCustom") { first.customize() }
        #endif
        _draft=State(initialValue:first)
    }
    private var dirty: Bool { draft.changes != context.saved.changes }
    private var problem: String? { context.problem(draft) }
    private var plan: FX.Plan? { try? draft.plan(resolution:context.resolution,screen:context.screen).get() }
    private var choices: [(String,String)] {
        var picks=[("","关闭")]
        if context.automaticRoute != nil { picks.append(("auto","自动")) }
        return picks+FX.presets.map { ($0.0,$0.1) }+[("custom","自定义")]
    }
    var body: some View {
        NavigationStack {
            ScrollViewReader { tracker in
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        Text(verbatim:context.title).font(.headline).lineLimit(2).foregroundStyle(DeckInk.muted)
                        presets
                        if draft.enabled {
                            if draft.automatic {
                                Label(automaticNote,systemImage:"sparkles")
                                    .font(.subheadline).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
                            } else { sourcePicker }
                            if draft.custom { manual }
                            if let issue=problem {
                                Label(issue,systemImage:"exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.medium)).foregroundStyle(.orange)
                                    .fixedSize(horizontal:false,vertical:true)
                            } else if let plan {
                                geometry(plan)
                                instructions(plan)
                            }
                        } else {
                            Label("使用游戏原来的分辨率和超分设置。",systemImage:"display")
                                .font(.subheadline).foregroundStyle(DeckInk.muted)
                        }
                        if let last=context.last { receipt(last) }
                        if let issue { Text(verbatim:issue).foregroundStyle(.orange).font(.callout) }
                        if dirty {
                            Text("仅保存到这个游戏，下次启动生效。")
                                .font(.footnote).foregroundStyle(DeckInk.muted)
                        }
                    }
                    .padding(.horizontal,21).padding(.top,12).padding(.bottom,30)
                    .frame(maxWidth:740,alignment:.leading).frame(maxWidth:.infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of:focus.focused) { _,id in
                    guard focus.controllerActive, let id, id.hasPrefix(layer) else {return}
                    withAnimation(reduce ? nil : DeckInk.quick) { tracker.scrollTo(id) }
                }
            }
            .background(DeckInk.backdrop.ignoresSafeArea())
            .navigationTitle("MetalFX 超分辨率")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button(dirty ? "取消" : "完成") { dismiss() }
                        .accessibilityIdentifier("fx.close")
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存",action:save).disabled(!dirty || problem != nil)
                        .opacity(dirty && problem == nil ? 1 : 0.46)
                        .accessibilityIdentifier("fx.save")
                }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button("完成") { field=nil }
                }
            }
        }
        .interactiveDismissDisabled(dirty)
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .tint(DeckInk.active)
        .onChange(of:draft) { _,_ in issue=nil; controls() }
        .onAppear {
            focus.openLayer(layer)
            focus.focused=optionID(draft.mode)
            controls()
        }
        .onDisappear {
            if focus.ownsLayer(layer) { focus.closeLayer(layer) }
        }
    }
    private func optionID(_ key: String) -> String { layer+"preset."+(key.isEmpty ? "off" : key) }
    private func controls() {
        guard focus.ownsLayer(layer) else { return }
        var bindings:[(BCDHint,() -> Void)]=[
            (.init(button:.a,title:"选择"),{}),
            (.init(button:.b,title:"返回"),{ if field != nil { field=nil } else { dismiss() } })
        ]
        if dirty && problem == nil { bindings.append((.init(button:.x,title:"保存"),save)) }
        focus.setHandlers(bindings)
    }
    private func save() {
        guard dirty, problem == nil else { return }
        do {
            try context.commit(draft)
            dismiss()
        } catch let error as DeckFXWriteError { issue=error.message }
        catch { issue=DeckFXWriteError.unavailable.message }
    }
    private func choose(_ value: String) {
        field=nil
        withAnimation(reduce ? nil : DeckInk.quick) {
            draft.mode=value
            if draft.automatic, let source=context.automaticRoute?.source { draft.source=source }
        }
    }
    private var presets: some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:type.isAccessibilitySize ? 136 : 69),spacing:8)],spacing:8) {
            ForEach(choices,id:\.0) { choice in
                let selected=draft.mode == choice.0
                let id=optionID(choice.0)
                Button { choose(choice.0) } label: {
                    VStack(spacing:6) {
                        Text(verbatim:choice.1).font(.subheadline.bold()).lineLimit(1)
                        if let p=FX.presets.first(where: { $0.0==choice.0 }) {
                            Text(verbatim:factor(p.2)+" × "+factor(p.3))
                                .font(.caption2.monospacedDigit()).opacity(0.8)
                        } else {
                            Image(systemName:choice.0.isEmpty ? "power" : choice.0 == "auto" ? "sparkles" : "slider.horizontal.3").font(.caption)
                        }
                    }
                    .padding(.vertical,8).frame(maxWidth:.infinity,minHeight:60)
                    .foregroundStyle(selected ? DeckInk.base : .white)
                    .background(selected ? DeckInk.active : DeckInk.inset,in:RoundedRectangle(cornerRadius:11))
                }
                .buttonStyle(DeckPress()).bcdFocusable(id,cornerRadius:11) { choose(choice.0) }.id(id)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(id)
            }
        }
    }
    private func factor(_ number: Double) -> String {
        String(format:"%g",locale:Locale(identifier:"en_US_POSIX"),number)
    }
    private var automaticNote: String {
        if context.automaticRoute?.dual == true {
            return "优先使用 DLSS。游戏调用 XeSS 时自动接入 MetalFX，无需切换 GLaDiOS 设置。"
        }
        if context.automaticRoute == .standby {
            return "已为动态加载准备 XeSS 接口。尚未检测到超分组件，游戏需要支持并调用 XeSS。"
        }
        return draft.xess ? "检测到 XeSS 超分组件。游戏调用 XeSS 时由 MetalFX 执行时域重建。"
                          : "检测到 DLSS 超分组件。本次启动会向游戏提供 NVIDIA 显卡信息和 MetalFX 接口。"
    }
    private var sourcePicker: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("第一段时域重建").font(.subheadline.bold())
            LazyVGrid(columns:[GridItem(.adaptive(minimum:type.isAccessibilitySize ? 230 : 155),spacing:7)],spacing:7) {
                route("ngx","DLSS → MetalFX","cpu")
                if context.canXeSS || draft.xess { route("xess","XeSS → MetalFX","cpu") }
                route("native","游戏自身","gamecontroller")
            }
            if draft.ngx {
                Text("仅本次游戏会话向游戏报告 NVIDIA 显卡。需要 64 位 DX12 游戏提供 DLSS 超分辨率。")
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
            } else if draft.xess {
                Text("需要 64 位 DX12 游戏提供 XeSS 超分辨率。游戏调用 XeSS 接口时由 MetalFX 执行时域重建，不运行 Intel XeSS 算法。")
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
            } else {
                Text("保留游戏自己的时域算法。在游戏中调整渲染比例，GLaDiOS 负责最后的空域放大。")
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
            }
        }
    }
    private func route(_ key:String,_ title:String,_ icon:String) -> some View {
        let current=draft.source == key
        let id=layer+"backend."+key
        let pick={ draft.source=key }
        return Button(action:pick) {
            HStack(spacing:7) {
                Image(systemName:current ? "checkmark.circle.fill" : icon)
                Text(verbatim:title).font(.subheadline.bold()).minimumScaleFactor(0.8)
            }
            .padding(.horizontal,7).frame(maxWidth:.infinity,minHeight:45)
            .background(current ? DeckInk.active.opacity(0.16) : DeckInk.inset,in:RoundedRectangle(cornerRadius:11))
            .foregroundStyle(current ? DeckInk.active : .white)
        }.buttonStyle(DeckPress()).bcdFocusable(id,cornerRadius:11,action:pick).id(id)
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier(id)
    }

    private var manual: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("自定义").font(.headline)
                Spacer()
                Button("全部自动") { draft.input=""; draft.temporal=""; draft.spatial="" }
                    .font(.subheadline.weight(.semibold))
            }
            manualField("渲染分辨率","宽 × 高",FX.input,$draft.input)
            Divider()
            manualField("时域倍率","1.00 – 2.00",FX.temporal,$draft.temporal)
            Divider()
            manualField("空域倍率","1.00 – 2.00",FX.spatial,$draft.spatial)
            Text("留空自动推算。可填任意两项，三项都填时需与最终分辨率吻合。分辨率使用偶数宽高。")
                .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
        }
        .padding(15).background(DeckInk.inset,in:RoundedRectangle(cornerRadius:15))
    }
    private func manualField(_ title:String,_ hint:String,_ key:String,_ binding:Binding<String>) -> some View {
        let id=layer+key
        return HStack(spacing:8) {
            Text(verbatim:title).font(.subheadline.weight(.medium))
            Spacer(minLength:4)
            TextField(hint,text:binding)
                .font(.body.monospacedDigit()).multilineTextAlignment(.trailing)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .keyboardType(key==FX.input ? .asciiCapable : .decimalPad)
                .submitLabel(.done).onSubmit { field=nil }
                .padding(.horizontal,12).frame(maxWidth:185,minHeight:44)
                .background(DeckInk.base,in:RoundedRectangle(cornerRadius:8))
                .focused($field,equals:key)
                .onChange(of:binding.wrappedValue) { _, value in
                    if value.count>24 { binding.wrappedValue=String(value.prefix(24)) }
                }
                .accessibilityLabel(Text(verbatim:title))
                .accessibilityIdentifier(id)
        }.bcdFocusable(id,cornerRadius:9) { field=key }.id(id)
    }
    private func geometry(_ plan: FX.Plan) -> some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:6) {
                Text("预计输出").font(.headline)
                Spacer()
                if !draft.custom {
                    Button("基于此档微调") {
                        withAnimation(reduce ? nil : DeckInk.quick) { draft.customize() }
                    }.font(.subheadline.weight(.semibold))
                        .bcdFocusable(layer+"customize") { draft.customize() }.id(layer+"customize")
                }
            }
            ViewThatFits(in:.horizontal) {
                HStack(spacing:9) {
                    phase("渲染",plan.render,DeckInk.muted)
                    arrow
                    phase(draft.bridged ? "时域重建" : "游戏输出",plan.middle,DeckInk.active)
                    arrow
                    phase(plan.middle==plan.output ? "直接输出" : "空域放大",plan.output,DeckInk.green)
                }
                VStack(alignment:.leading,spacing:10) {
                    compactPhase("渲染",plan.render,DeckInk.muted)
                    compactPhase(draft.bridged ? "时域重建" : "游戏输出",plan.middle,DeckInk.active)
                    compactPhase(plan.middle==plan.output ? "直接输出" : "空域放大",plan.output,DeckInk.green)
                }
            }
            Text(verbatim:plan.factors).foregroundStyle(DeckInk.muted).font(.subheadline.monospacedDigit())
        }.padding(16).background(DeckInk.inset,in:RoundedRectangle(cornerRadius:15))
    }
    private var arrow: some View {
        Image(systemName:"arrow.right").font(.caption.bold()).foregroundStyle(DeckInk.dim)
    }
    private func phase(_ title:String,_ size:FX.Size,_ color:Color) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Text(verbatim:title).font(.caption.weight(.medium)).foregroundStyle(color)
            Text(verbatim:size.description).font(.headline.monospacedDigit()).fixedSize()
                .contentTransition(.numericText())
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func compactPhase(_ title:String,_ size:FX.Size,_ color:Color) -> some View {
        HStack {
            Text(verbatim:title).font(.subheadline.weight(.medium)).foregroundStyle(color)
            Spacer()
            Text(verbatim:size.description).font(.headline.monospacedDigit())
        }
    }
    private func instructions(_ plan: FX.Plan) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Label("游戏内设置",systemImage:"gamecontroller.fill").font(.subheadline.bold())
            let dual = draft.automatic && context.automaticRoute?.dual == true
            Text(verbatim:dual ? "优先选 DLSS。若游戏只提供 XeSS，请选 XeSS 并应用。"
                               : plan.gameNote(path:draft.source,wukong:context.wukong))
                .font(.callout).fixedSize(horizontal:false,vertical:true)
            if draft.bridged {
                Text("请关闭游戏内的帧生成。如需插帧，可在 GLaDiOS 的「显示 › 帧生成」中单独选择 MetalFX。")
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
            }
            if plan.middle != plan.output {
                Text("界面和字幕随最后一段放大。如文字偏糊，可降低空域倍率。")
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
            }
            if context.overrides {
                Label("现有启动参数指定了分辨率，游戏可能沿用该值。",systemImage:"exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
    }
    private func receipt(_ last: DeckFXHistory) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Label("上次运行实测",systemImage:"waveform.path.ecg").font(.headline)
            Text(verbatim:last.status).font(.subheadline.weight(.medium))
                .foregroundStyle(last.temporal == nil ? .white : DeckInk.green)
            if draft.bridged, draft.enabled, !dirty, let plan, let widths=last.temporalWidths,
               let actual=plan.observedPercent(input:widths.input,target:widths.target) {
                Label("上次记录的时域输入约为 \(actual)%，当前目标为 \(plan.gameScale)。请核对游戏内的清晰度或动态分辨率。",systemImage:"exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            }
            if let item=last.temporal { measurement("时域",item) }
            if let item=last.spatial { measurement("空域",item) }
            Text(verbatim:last.detail).foregroundStyle(DeckInk.muted).font(.footnote)
                .fixedSize(horizontal:false,vertical:true)
        }
        .frame(maxWidth:.infinity,alignment:.leading).padding(16)
        .background(DeckInk.inset,in:RoundedRectangle(cornerRadius:15))
    }
    private func measurement(_ label:String,_ item:String) -> some View {
        HStack(spacing:8) {
            Text(verbatim:label).foregroundStyle(DeckInk.muted)
            Spacer()
            Text(verbatim:item).font(.subheadline.monospacedDigit()).minimumScaleFactor(0.82)
        }.font(.subheadline)
    }
}

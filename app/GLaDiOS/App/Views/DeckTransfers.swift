// Modified 2026-12-28 for GLaDiOS. Respect the completion row's display zone and interface locale.
import SwiftUI

private extension Array where Element == BCDDownload {
    var rate: Double {
        reduce(0.0) { sum,job in
            let n=job.bytesPerSecond
            return sum + (job.paused || job.failed != nil || !n.isFinite || n <= 0 ? 0 : n)
        }
    }
}

struct DeckDownloadShortcut: View {
    @EnvironmentObject private var store: BCDStore
    @Environment(DeckNavigation.self) private var nav
    var body: some View {
        if let first = store.downloads.first {
            Button { nav.tab = .downloads } label: {
                HStack(spacing:14) {
                    Image(systemName:"arrow.down.circle").font(.title2).foregroundStyle(DeckInk.active)
                    VStack(alignment:.leading,spacing:7) {
                        Text(verbatim:first.title).lineLimit(1)
                        ProgressView(value:first.fraction).tint(DeckInk.active)
                    }
                    Text(verbatim:DeckBandwidth.format(store.downloads.rate)).font(.caption.monospacedDigit())
                    Image(systemName:"chevron.right")
                }.padding(17).background(DeckInk.inset,in:RoundedRectangle(cornerRadius:14))
            }.buttonStyle(DeckPress()).bcdFocusable("home.downloads") { nav.tab = .downloads }.id("home.downloads")
        }
    }
}

struct DeckTransfers: View {
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @EnvironmentObject private var store: BCDStore
    @EnvironmentObject private var focus: BCDFocus
    @Environment(DeckNavigation.self) private var nav
    @Environment(DeckHub.self) private var hub
    @Environment(\.deck) private var m
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var meter = DeckBandwidth()

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment:.leading,spacing:m.compact ? 13 : 22) {
                    HStack(spacing:10) {
                        Text("下载").font(.title.bold())
                        if !store.downloads.isEmpty {
                            Text("\(store.downloads.count)").font(.headline.monospacedDigit()).foregroundStyle(DeckInk.muted)
                        }
                        Spacer()
                        DeckIcon(symbol:"internaldrive",label:"存储空间",size:44,outlined:true) { nav.open(.storage) }
                            .bcdFocusable("downloads.storage") { nav.open(.storage) }.id("downloads.storage")
                    }
                    if !store.downloads.isEmpty {
                        graph
                        ForEach(store.downloads) { job in
                            DeckTransferRow(job:job).id("downloads."+job.id)
                        }
                    } else {
                        VStack(spacing:17) {
                            DeckBlank(title:"下载队列为空",note:"从游戏库选择一款游戏就可以开始安装。",symbol:"arrow.down.circle")
                            DeckAction(name:"打开游戏库",symbol:"books.vertical",tone:.subdued) { nav.library(hub) }
                                .bcdFocusable("downloads.library") { nav.library(hub) }.id("downloads.library")
                        }.padding(.vertical,m.compact ? 6 : 23)
                    }
                    if !store.finishedToday.isEmpty {
                        let dates = DeckHistoryDates(locale: locale)
                        DeckHeading(text:dates.deckText("今天完成", "Completed Today"),count:store.finishedToday.count)
                        ForEach(store.finishedToday) { job in
                            HStack {
                                Image(systemName:"checkmark.circle.fill").foregroundStyle(DeckInk.green)
                                Text(verbatim:job.title).lineLimit(1)
                                Spacer()
                                Text(verbatim:BCDFormat.bytes(job.bytes)).foregroundStyle(DeckInk.muted)
                                Text(verbatim:dates.finished(job.finished, in:timeZone)).foregroundStyle(DeckInk.muted)
                            }.font(.subheadline)
                        }
                    }
                    storage
                }
                .padding(.horizontal,m.margin).padding(.top,m.compact ? 12 : 23).padding(.bottom,28)
            }
            .onChange(of:focus.focused) { _,id in
                guard focus.controllerActive,let id,id.hasPrefix("downloads.") else { return }
                withAnimation(reduce ? nil : DeckInk.quick) { reader.scrollTo(id.hasSuffix(".cancel") ? String(id.dropLast(7)) : id,anchor:.center) }
            }
        }
        .onChange(of:store.downloads.map(\.id)) { _,jobs in
            guard focus.ownsRoot("downloads."),let id=focus.focused,id.hasPrefix("downloads."),
                  id != "downloads.storage",!jobs.contains(where:{id=="downloads."+$0 || id=="downloads."+$0+".cancel"}) else {return}
            focus.focused=jobs.first.map { "downloads."+$0 } ?? "downloads.library"
        }
        .onChange(of:store.downloads,initial:true) { _,jobs in
            meter.push(jobs.rate,at:Int(ProcessInfo.processInfo.systemUptime))
        }
    }
    private var graph: some View {
        // Leave room for the first task's Pause / Resume / Retry buttons
        // on a landscape phone, including an error line after a failed job.
        let inline = m.compact && !m.accessibility && m.width - 2 * m.margin >= 500
        let layout = inline ? AnyLayout(HStackLayout(spacing:0))
                            : AnyLayout(VStackLayout(alignment:.leading,spacing:5))
        return layout {
            HStack(alignment:.center,spacing:18) {
                stat("当前速度",DeckBandwidth.format(meter.live))
                Divider().frame(height:32)
                stat("本页峰值",DeckBandwidth.format(meter.peak))
                if !inline { Spacer() }
            }
            .padding(.horizontal,19).padding(.top,inline ? 0 : 17)
            .layoutPriority(1)
            Canvas { context,size in
                let points=meter.history
                let scale=max(points.max() ?? 0,1)
                var line=Path()
                let dx=size.width/59
                for (index,value) in points.enumerated() {
                    let p=CGPoint(x:CGFloat(60-points.count+index)*dx,y:size.height*(1-0.92*value/scale))
                    if index==0 { line.move(to:p) } else { line.addLine(to:p) }
                }
                let color=DeckInk.active
                context.stroke(line,with:.color(color),lineWidth:2)
                if points.count<=1, let last=line.currentPoint {
                    context.fill(Path(ellipseIn:CGRect(x:last.x-4,y:last.y-4,width:8,height:8)),with:.color(color))
                } else if !points.isEmpty {
                    line.addLine(to:CGPoint(x:size.width,y:size.height))
                    line.addLine(to:CGPoint(x:CGFloat(60-points.count)*dx,y:size.height))
                    line.closeSubpath()
                    context.fill(line,with:.linearGradient(Gradient(colors:[color.opacity(0.35),color.opacity(0.035)]),
                                                               startPoint:.zero,endPoint:CGPoint(x:0,y:size.height)))
                }
            }.frame(height:m.compact ? 61 : 95).accessibilityHidden(true)
        }
        .background(DeckInk.inset,in:RoundedRectangle(cornerRadius:16))
        .clipShape(RoundedRectangle(cornerRadius:16))
    }
    private func stat(_ title:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(verbatim:title).font(.footnote).foregroundStyle(DeckInk.muted)
            Text(verbatim:value).font(.system(size:m.upright ? 17 : 21,weight:.bold,design:.rounded)).monospacedDigit()
        }.lineLimit(1).minimumScaleFactor(0.7)
    }
    private var storage: some View {
        VStack(alignment:.leading,spacing:11) {
            Divider()
            if let free=store.system.freeDeviceBytes,let total=store.system.totalDeviceBytes,total>0 {
                HStack {
                    Label("设备存储",systemImage:"internaldrive")
                    Spacer()
                    Text("可用 \(BCDFormat.bytes(free)) / \(BCDFormat.bytes(total))")
                }.font(.subheadline)
                ProgressView(value:min(1,max(0,1-Double(free)/Double(total)))).tint(DeckInk.muted)
            }
            if let free=store.system.freeExternalBytes {
                Label("外接存储可用 \(BCDFormat.bytes(free))",systemImage:"externaldrive")
            }
            if #available(iOS 26,*) {
                Text("运行游戏时下载会暂停。系统允许 Steam 后台下载时，可从实时活动查看进度。若下载暂停，请返回 GLaDiOS 继续。")
            } else {
                Text("离开 GLaDiOS 或运行游戏时下载会暂停。返回后可继续。")
            }
        }.font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
    }
}

private struct DeckTransferRow: View {
    let job: BCDDownload
    @EnvironmentObject private var store: BCDStore
    @Environment(DeckHub.self) private var hub
    @Environment(\.bcdMenu) private var menu
    @Environment(\.deck) private var m
    private var key: String { "downloads."+job.id }
    private var command: BCDDownloadButton { .init(paused:job.paused,failed:job.failed != nil) }
    private var actionTitle: String { job.failed != nil ? "重试" : job.paused ? "继续" : "暂停" }
    private var eta: String? {
        guard !command.resumes,job.bytesPerSecond.isFinite,job.bytesPerSecond>1,job.totalBytes>job.doneBytes else {return nil}
        let remaining=Double(job.totalBytes)-Double(job.doneBytes)
        let mins=Int(min(1e8,ceil(remaining/job.bytesPerSecond/60)))
        return mins>=60 ? "约 \(mins/60) 小时 \(mins%60) 分钟" : "约 \(mins) 分钟"
    }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:15) {
                if let item=hub.item(job.id), !m.upright {
                    BCDGameArt(game:item.game,kind:.header)
                        .frame(width:m.narrow ? 111 : 156,height:m.narrow ? 55 : 74)
                        .clipShape(RoundedRectangle(cornerRadius:7))
                }
                VStack(alignment:.leading,spacing:7) {
                    HStack {
                        Text(verbatim:job.title).lineLimit(1).font(.headline)
                        Spacer(minLength:3)
                        Text(DeckBandwidth.displayedFraction(done:job.doneBytes,total:job.totalBytes),
                             format:.percent.precision(.fractionLength(1))).monospacedDigit()
                    }
                    ProgressView(value:job.fraction).tint(job.failed == nil ? DeckInk.active : .orange)
                    HStack(spacing:8) {
                        if job.totalBytes > job.doneBytes, job.fraction >= 0.999 {
                            Text("剩余 \(BCDFormat.bytes(job.totalBytes - job.doneBytes))")
                        } else {
                            Text("\(BCDFormat.bytes(job.doneBytes)) / \(BCDFormat.bytes(job.totalBytes))")
                        }
                        Spacer(minLength:0)
                        if let eta { Text(verbatim:eta) }
                    }.font(.caption).foregroundStyle(DeckInk.muted).lineLimit(1)
                }
            }
            if let error=job.failed { Text(verbatim:error).font(.footnote).foregroundStyle(.orange).textSelection(.enabled) }
            HStack(spacing:12) {
                if let source=job.source,!source.isEmpty {
                    Text(verbatim:source).font(.caption).lineLimit(1).foregroundStyle(DeckInk.muted)
                }
                Spacer(minLength:1)
                DeckAction(name:actionTitle,symbol:command.symbol,tone:.subdued,small:true,action:toggle)
                    .bcdFocusable(key,action:toggle)
                    .disabled(store.windowsRunning && (store.windowsClosing || store.windowsStarting))
                DeckIcon(symbol:"xmark",label:"停止下载",size:44,outlined:true,action:ask)
                    .bcdFocusable(key+".cancel",action:ask)
            }
        }.padding(17).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:14))
    }
    private func ask() {
        menu?.confirm(.init(title:"停止下载「\(job.title)」？",
                            message:"新装会清除已下载内容，更新会保留原版本。",
                            confirm:"停止下载",destructive:true,defaultCancel:true)) {
            guard store.downloads.contains(where: { $0.id == job.id }) else { return }
            store.actions?.cancelDownload(job.id)
        }
    }
    private func toggle() {
        guard let live=store.downloads.first(where:{$0.id==job.id}),live.paused==job.paused,live.failed==job.failed else {return}
        if !command.resumes { store.actions?.pauseDownload(job.id);return }
        guard store.windowsRunning else { store.actions?.resumeDownload(job.id);return }
        guard !store.windowsStarting && !store.windowsClosing else {return}
        menu?.confirm(.init(title:"停止 Windows 并继续下载？",message:"所有 Windows 程序都将关闭，未保存的更改会丢失。",
                             confirm:"停止 Windows",destructive:true,defaultCancel:true)) {
            store.actions?.resumeDownload(job.id)
            store.stopWindows?()
        }
    }
}

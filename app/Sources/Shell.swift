import SwiftUI

// App shell: grouped sidebar, the module in the middle and the assistant as a right-side inspector
// available everywhere (it knows which module is on screen).

enum Section: String, CaseIterable, Identifiable {
    case home = "Inicio", mymac = "Mi Mac", space = "Espacio", performance = "Rendimiento", protection = "Protección"
    case agents = "Sesiones de IA", accounts = "Cuentas y límites"
    case projects = "Proyectos y datos"
    case settings = "Ajustes"
    var id: String { rawValue }
    var title: String { L10n.text(rawValue) }     // the raw value is an identifier: the engine sends it

    var icon: String {
        switch self {
        case .home: return "house"
        case .mymac: return "laptopcomputer"
        case .space: return "internaldrive"
        case .performance: return "gauge.with.dots.needle.67percent"
        case .protection: return "lock.shield"
        case .agents: return "sparkles"
        case .accounts: return "person.2.crop.square.stack"
        case .projects: return "square.stack.3d.up"
        case .settings: return "gearshape"
        }
    }

    /// Suggested questions for the assistant on this screen.
    var suggestions: [String] {
        switch self {
        case .home: return [L("¿Por qué va lento mi Mac?"), L("¿Qué me recomiendas hacer hoy?"), L("¿Cómo está mi Mac en general?")]
        case .mymac: return [L("¿Mi Mac tiene suficiente memoria para lo que hago?"), L("¿Cómo está la batería?"), L("Explícame las características de mi Mac")]
        case .space: return [L("¿Qué puedo borrar sin riesgo?"), L("¿Qué hay en lo que no se pudo medir?"), L("¿Cómo libero 20 GB?")]
        case .performance: return [L("¿Qué está consumiendo más ahora?"), L("¿Por qué se puso lento hace un rato?"), L("¿Qué pasó antes del último reinicio?")]
        case .protection: return [L("¿Qué riesgo arreglo primero?"), L("¿Mis claves están expuestas?"), L("¿Qué puertos están abiertos?")]
        case .agents: return [L("¿Qué sesiones puedo cerrar?"), L("¿Cuál sesión gasta más?"), L("¿Por qué esta sesión usa tanta memoria?")]
        case .accounts: return [L("¿Cuánto me queda del límite de cada cuenta?"), L("¿Qué cuenta uso para una tarea larga?"), L("¿En qué proyecto gasto más?")]
        case .projects: return [L("¿Qué proyectos no uso?"), L("¿Qué bases de datos sobran?"), L("¿Qué hay en Docker que pueda borrar?")]
        case .settings: return [L("Pon la batería en la isla, a la izquierda"), L("Usa animales en vez de caras en la isla"), L("Pon el perfil de reunión")]
        }
    }
}

struct SidebarGroup: Identifiable {
    let title: String
    let sections: [Section]
    var id: String { title }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var router = Router.shared
    @State private var stopConfirm = false
    @AppStorage("onboarded") private var onboarded = false
    @AppStorage("aiMode") private var aiMode = "auto"
    @State private var showOnboarding = false
    @State private var wide = true
    @State private var chatAutoHidden = false
    /// Below this window width the chat (≥ 300) leaves the content too little room.
    static let chatMinWindow: CGFloat = 1180
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var sidebarAutoHidden = false

    /// Opened by hand in a narrow window, the chat takes the sidebar's place.
    private func makeRoom() {
        let tight = router.showChat && !wide
        guard tight != sidebarAutoHidden else { return }
        sidebarAutoHidden = tight
        columns = tight ? .detailOnly : .all
    }

    /// AI modules: as chosen in the onboarding, or only when this Mac has Claude/Codex accounts or sessions.
    var hasAI: Bool {
        if aiMode == "on" { return true }
        if aiMode == "off" { return false }
        return !(store.full?.agents.sessions.isEmpty ?? true) || !(store.full?.agents.limits?.accounts?.isEmpty ?? true)
    }
    var groups: [SidebarGroup] {
        var g = [SidebarGroup(title: L("General"), sections: [.home, .mymac, .space, .performance, .protection])]
        if hasAI { g.append(SidebarGroup(title: L("Agentes de IA"), sections: [.agents, .accounts])) }
        g.append(SidebarGroup(title: L("Para devs"), sections: [.projects]))
        g.append(SidebarGroup(title: "Macman", sections: [.settings]))
        return g
    }
    var section: Section { router.section ?? .home }
    // fixed when the question is asked: a refresh must not swap the app under the dialog
    @State private var quitTarget: AppUsage?
    @State private var showQuit = false

    private func askQuit() {
        guard router.pendingQuit else { return }
        router.pendingQuit = false
        Task {
            quitTarget = topQuittableApp(await store.appsNow())
            showQuit = true
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $router.section) {
                ForEach(groups) { g in
                    SwiftUI.Section(g.title) {
                        ForEach(g.sections) { s in Label(s.title, systemImage: s.icon).tag(s) }
                    }
                }
            }
            .panelBackdrop()
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) {
                if let st = store.status {
                    HStack(spacing: 6) {
                        Image(systemName: st.level.symbol).foregroundStyle(st.level.color)
                        Text(st.title).font(.caption)
                        Spacer()
                    }
                    .padding(10)
                }
            }
        } detail: {
            ZStack {      // one view for the toolbar and the assistant, whatever the section
              if section == .settings { SettingsView() } else { ScrollView {
                Group {
                    if store.health == nil {
                        LoadingSkeleton(title: L("Revisando tu Mac"), layout: .overview)
                    } else {
                        switch section {
                        case .home: HomeView()
                        case .mymac: MyMacView()
                        case .space: SpaceView()
                        case .performance: PerformanceView()
                        case .protection: SecurityView()
                        case .agents: SessionsView()
                        case .accounts: SpendView()
                        case .projects: ExploreView()
                        case .settings: EmptyView()      // a form scrolls by itself: see above
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: 1060, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
              }.softTopEdge() }
            }
            .navigationTitle(section.title)
            .toolbarBackdrop()
            .toolbar {
                ToolbarItemGroup {
                    Button { store.refreshFull() } label: { Label("Actualizar", systemImage: "arrow.clockwise") }
                    Button { withAnimation(.snappy) { router.showChat.toggle() } } label: {
                        Label("Asistente", systemImage: "bubble.left.and.text.bubble.right")
                    }
                    .keyboardShortcut("k", modifiers: .command)
                    .help("Asistente (⌘K)")
                }
            }
            .inspector(isPresented: $router.showChat) {
                ChatView()
                    .panelBackdrop()
                    .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
            }
        }
        .buttonBorderShape(.capsule)
        .frame(minWidth: 900, minHeight: 620)
        .windowBackdrop()
        // The chat closes by itself when the window gets too narrow for it and the content (which
        // otherwise squeezes the sidebar), and comes back when there is room again. Only on
        // crossing the threshold, so opening it by hand in a narrow window is respected.
        .background(GeometryReader { g in
            Color.clear
                .onAppear { wide = g.size.width >= Self.chatMinWindow; if !wide && router.showChat { router.showChat = false; chatAutoHidden = true } }
                .onChange(of: g.size.width >= Self.chatMinWindow) { _, isWide in
                    wide = isWide
                    if !isWide && router.showChat {
                        withAnimation(.snappy) { router.showChat = false }
                        chatAutoHidden = true
                    } else if isWide && chatAutoHidden {
                        withAnimation(.snappy) { router.showChat = true }
                        chatAutoHidden = false
                    }
                }
        })
        .onChange(of: router.showChat) { _, v in if v { chatAutoHidden = false }; makeRoom() }
        .onChange(of: wide) { _, _ in makeRoom() }
        .sheet(isPresented: $router.showCloseIdle) { CloseIdleSheet().environmentObject(store).sheetBackdrop() }
        .sheet(isPresented: $router.showReport) { ReportSheet().sheetBackdrop() }
        .sheet(isPresented: $router.showAlerts) { AlertsSheet().environmentObject(store).sheetBackdrop() }
        .sheet(isPresented: $showOnboarding) { OnboardingView().sheetBackdrop() }
        .onAppear {
            if !onboarded { showOnboarding = true }
            // asked while the window was closed (its content was not there to notice)
            stopConfirm = router.pendingStop != nil
            askQuit()
            store.refreshFast()
        }
        .onChange(of: router.pendingQuit) { _, _ in askQuit() }
        .onChange(of: onboarded) { _, v in if !v { showOnboarding = true } }
        .onChange(of: router.pendingStop?.pid) { _, v in stopConfirm = v != nil }
        .confirmationDialog(quitTarget.map { "¿Cerrar \(friendlyApp($0.app))?" } ?? "No hay una app para cerrar",
                            isPresented: $showQuit) {
            if let a = quitTarget {
                Button("Cerrar \(friendlyApp(a.app)) (\(fmtMem(a.memory_mb)))") { quitApp(a, store: store) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(quitTarget == nil ? "Lo que más memoria usa ahora no es una app que se pueda cerrar desde aquí."
                 : "De lo que se puede cerrar, es lo que más memoria usa. Se cierra como si la cerraras tú: si tiene algo sin guardar, te lo preguntará.")
        }
        .confirmationDialog("¿Detener «\(router.pendingStop?.name ?? "")»?", isPresented: $stopConfirm) {
            Button("Detener") {
                if let p = router.pendingStop { Task { await store.stop(pids: [p.pid], starts: p.start.map { [String(p.pid): $0] }) } }
                router.pendingStop = nil
            }
            Button("Cancelar", role: .cancel) { router.pendingStop = nil }
        } message: {
            Text("Se cierra de forma ordenada. Si era un programa que necesitas, vuelve a abrirlo desde su proyecto o app.")
        }
        .overlay(alignment: .bottom) {
            if let e = store.lastError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Macman no pudo revisar tu Mac.").font(.callout)
                    Button("Reintentar") { store.lastError = nil; store.refreshFull() }
                    Button { store.lastError = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .help(e)
                .padding(10).floatingGlass(in: .capsule).padding()
            } else if let n = store.notice {
                Label(n.text, systemImage: n.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor).font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 10).floatingGlass(in: .capsule).padding()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: n) { try? await Task.sleep(for: .seconds(n.ok ? 3 : 7)); if !Task.isCancelled { withAnimation { store.notice = nil } } }
            }
        }
    }
}

// MARK: - Home

/// What the user should do right now, as one button.
struct PrimaryAction {
    let title: String
    let icon: String
    let run: () -> Void
}

struct HomeView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var care: CareStore
    @ObservedObject private var router = Router.shared
    @State private var showAllAdvice = false

    var primary: PrimaryAction? {
        guard let h = store.health else { return nil }
        let sleeping = (store.full?.agents.sessions ?? []).filter(\.isCloseable)
        if h.diskLevel > .ok {
            return PrimaryAction(title: L("Liberar espacio"), icon: "internaldrive") { router.open(.space); router.triggerClean = true }
        }
        if h.memory.pressure != "normal" && !sleeping.isEmpty {
            let mb = sleeping.reduce(0) { $0 + $1.totalMemMB }
            return PrimaryAction(title: L("Cerrar sesiones dormidas (\(fmtMem(mb)))"), icon: "moon.zzz") { router.showCloseIdle = true }
        }
        if h.memory.pressure != "normal" {
            return PrimaryAction(title: L("Ver qué consume"), icon: "gauge.with.dots.needle.67percent") { router.open(.performance) }
        }
        return nil
    }

    var body: some View {
        if let h = store.health, let st = store.status {
            VStack(alignment: .leading, spacing: 18) {
                StatusBanner(status: st, action: primary)
                NotificationsOffCard()
                IslandInvite()
                PausedStrip(boxed: true)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                    Tile(title: L("Velocidad"), icon: "gauge.with.dots.needle.67percent", level: speedLevel(h),
                         value: [L("Bien"), L("Exigido"), L("Al límite")][speedLevel(h).rawValue],
                         detail: L("Memoria \(h.memoryUsedText) · procesador \(cpuState(h))")) { router.open(.performance) }
                    Tile(title: L("Espacio"), icon: "internaldrive", level: h.diskLevel,
                         value: L("\(fmtDisk(h.disk_gb.free)) libres"), detail: L("de \(fmtDisk(h.disk_gb.total))")) { router.open(.space) }
                    Tile(title: L("Protección"), icon: "lock.shield", level: protectionLevel,
                         value: protectionText, detail: protectionDetail) { router.open(.protection) }
                }
                ScanCard()
                SmartCareCard()
                if let a = store.full?.agents, !a.sessions.isEmpty {
                    Card {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .center, spacing: DS.Space.l) {
                                AgentsSummaryInline(agents: a).fixedSize()
                                Divider().frame(height: 40)
                                LimitsStrip().fixedSize()
                                Spacer(minLength: DS.Space.l)
                                Button("Ver sesiones") { router.open(.agents) }
                            }
                            VStack(alignment: .leading, spacing: DS.Space.m) {
                                AgentsSummaryInline(agents: a)
                                HStack(alignment: .center) {
                                    LimitsStrip()
                                    Spacer(minLength: DS.Space.l)
                                    Button("Ver sesiones") { router.open(.agents) }
                                }
                            }
                        }
                    }
                }
                if ScanStore.shared.result == nil, let advice = store.full?.advice, !advice.isEmpty {      // the scan has them too
                    Card(title: L("Lo que te recomiendo")) {
                        ForEach(showAllAdvice ? advice : Array(advice.prefix(3))) { a in
                            AdviceRow(item: a)
                            if a.id != (showAllAdvice ? advice : Array(advice.prefix(3))).last?.id { Divider() }
                        }
                        if advice.count > 3 {
                            Button(showAllAdvice ? "Ver menos" : "Ver las \(advice.count) recomendaciones") { withAnimation(.snappy) { showAllAdvice.toggle() } }
                                .buttonStyle(.link)
                        }
                    }
                }
                RecentAlertsCard()
            }
            .task { await loadProtection() }
        }
    }

    // protection summary: from the latest Smart Care report, or a fresh audit once per launch
    @State private var security: [String: Int]?
    // The same numbers as the Smart Care report when there is one; a fresh audit otherwise.
    private var counts: [String: Int]? { care.latest?.security?.counts ?? security }
    private var protectionLevel: Level {
        guard let s = counts else { return .ok }
        return (s["high"] ?? 0) > 0 || (s["medium"] ?? 0) > 0 ? .busy : .ok
    }
    private var protectionText: String {
        guard let s = counts else { return L("Revisando…") }
        let high = s["high"] ?? 0, med = s["medium"] ?? 0
        return high > 0 ? L("\(high) \(high == 1 ? L("cosa") : L("cosas")) que revisar") : (med > 0 ? L("\(med) mejoras posibles") : L("Todo en orden"))
    }
    private var protectionDetail: String {
        guard let s = counts, (s["high"] ?? 0) > 0 else { return L("Sistema, red, claves y agentes") }
        return L("Importantes · sistema, red, claves y agentes")
    }
    private func loadProtection() async {
        if care.latest == nil { await care.load(root: store.root) }
        guard security == nil, care.latest?.security == nil else { return }
        let root = store.root
        let data = await Task.detached { Store.run(root, ["security"]) }.value
        if let data, let a = try? JSONDecoder().decode(Audit.self, from: data) { security = a.counts }
    }
}

struct AdviceRow: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var router = Router.shared
    let item: AdviceItem
    @State private var confirmStop = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.symbol)
                .foregroundStyle(item.color)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(item.title).font(.callout.weight(.semibold))
                    if let i = item.impact { Chip(text: i, color: .teal) }
                }
                Text(item.text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            actionButton
        }
        .padding(.vertical, 4)
        .confirmationDialog("¿Detener lo que quedó corriendo?", isPresented: $confirmStop) {
            Button("Detener") { Task { await store.stop(pids: item.args?.pids ?? [], starts: item.args?.starts) } }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("Se cierra de forma ordenada. Si lo necesitas, se vuelve a abrir desde su proyecto.") }
    }

    @ViewBuilder private var actionButton: some View {
        switch item.action {
        case "close-idle": Button("Cerrar sesiones…") { router.showCloseIdle = true }
        case "stop": Button("Detener…") { confirmStop = true }
        case "clean": Button("Liberar espacio") { router.open(.space); router.triggerClean = true }
        case "open":
            if let s = item.args?.section.flatMap(Section.init(rawValue:)) { Button("Ver") { router.open(s) } }
        default:
            Button(item.action == "setting" ? "¿Cómo lo hago?" : "Ayúdame") {
                router.pendingQuestion = item.question
                router.showChat = true
            }
        }
    }
}

struct Tile: View {
    let title: String
    let icon: String
    let level: Level
    let value: String
    let detail: String
    let open: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(title, systemImage: icon).font(DS.Typo.section).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    StatusMark(level: level)
                }
                Text(value).font(DS.Typo.metric).lineLimit(1).minimumScaleFactor(0.8)
                Text(detail).font(DS.Typo.meta).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .surface()
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(hover ? level.color.opacity(0.5) : .clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

struct AgentsSummaryInline: View {
    let agents: Agents
    var body: some View {
        let idle = agents.sessions.filter(\.isIdle).count
        StatRow(spacing: DS.Space.l) {
            Stat(value: "\(agents.sessions.count)", label: L("sesiones de IA"))
            Stat(value: "\(agents.sessions.filter(\.isWorking).count)", label: L("trabajando"))
            Stat(value: "\(idle)", label: L("dormidas"), color: idle > 0 ? .orange : .primary)
            Stat(value: fmtMem(agents.sessions.reduce(0) { $0 + $1.totalMemMB }), label: L("de memoria"))
        }
    }
}

// MARK: - Performance

struct PerformanceView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        if let h = store.health {
            VStack(alignment: .leading, spacing: 18) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                    Meter(title: L("Memoria"), icon: "memorychip", value: h.memoryUsedText,
                          fraction: h.memoryFraction, level: memoryLevel(h),
                          explain: L("En uso, como en el Monitor de Actividad. macOS llena la memoria a propósito: lo que importa es si está exigida."))
                    Meter(title: L("Procesador"), icon: "cpu", value: h.cpu.used_pct.map { "\(Int($0.rounded()))% · \(cpuState(h))" } ?? cpuState(h).capitalized,
                          fraction: h.cpu.used_pct.map { $0 / 100 } ?? cpuLoad(h), level: cpuLevel(h),
                          explain: cpuLoad(h) > 1
                            ? String(format: L("Tiene %.1f veces más trabajo del que puede hacer a la vez (%d núcleos)."), cpuLoad(h), h.cpu.cores)
                            : L("Tiene margen: sus \(h.cpu.cores) núcleos no están llenos."))
                    if let s = h.swap_mb {
                        Meter(title: L("Memoria de reserva en disco"), icon: "arrow.triangle.swap", value: String(format: "%.1f GB", s.used / 1024),
                              fraction: s.used / 1024 / Double(max(h.memory.ram_gb, 1)), level: h.swapLevel,
                              explain: L("Cuando la memoria no alcanza, usa el disco (más lento). Reiniciar la libera."))
                    }
                }
                HistoryCard()
                Card(title: L("Apps"), subtitle: L("Cada fila junta todos los procesos de una app. Se actualiza cada 5 segundos.")) {
                    let maxMB = Double(store.apps.first?.memory_mb ?? 1)
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                        GridRow {
                            Text("App")
                            Text("Memoria").gridColumnAlignment(.trailing)
                            Text("")
                            Text("Procesador").gridColumnAlignment(.trailing)
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Divider().gridCellColumns(4)
                        ForEach(store.apps) { a in
                            GridRow {
                                HStack(spacing: 8) {
                                    AppIcon(app: a.app, bundle: a.bundle, size: 20)
                                    Text(friendlyApp(a.app)).lineLimit(1)
                                    if a.processes > 1 { Text("\(a.processes)").font(.caption).foregroundStyle(.tertiary) }
                                }
                                Text(fmtMem(a.memory_mb)).monospacedDigit()
                                ProgressView(value: Double(a.memory_mb) / maxMB).tint(Color.accentColor).frame(width: 160)
                                Text(cpuWord(a.cpu_pct)).monospacedDigit()
                                    .foregroundStyle(a.cpu_pct >= 100 ? .red : (a.cpu_pct >= 40 ? .orange : .secondary))
                                    .help("\(a.cpu_pct)% de un núcleo (tu Mac tiene \(h.cpu.cores))")
                            }
                        }
                    }
                }
            }
        }
    }

    private func cpuWord(_ p: Int) -> String {
        p >= 100 ? L("muy ocupado · \(p)%") : (p >= 40 ? L("ocupado · \(p)%") : "\(p)%")
    }
}

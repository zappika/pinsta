import SwiftUI
import SwiftData
import CoreLocation
import MapKit

/// What the screen shows, kept outside the content so a refresh (which rebuilds
/// it) changes nothing you can see: filters, the open sheet, the location fix.
@Observable
final class Screen {
    var city: String?
    var category: PlaceCategory?
    /// A sub-row of the What menu (`Subtypes`), within `category`.
    var subtype: String?
    var adding = false
    var editing: Place?
    var here: CLLocation?
    /// The empty list's tutorial page, kept while the save sheet opens and closes.
    var tutorialPage = 0
    /// The tutorial sent them to Instagram; coming back with the list still empty means they got stuck.
    var wentToInstagram = false
    var leftForInstagram = false
    /// Back from Instagram with nothing saved: the tutorial shows the step they likely missed.
    var stuck = false
    /// `LocationPrimer` is up: the list reached `NearMe.askAfter` places, location never asked.
    var askingLocation = false
    /// "Been to any of these?" is up with these places (`AskVisit`).
    var askingVisit: [Place]?
    /// The notification primer is up, naming this city (`NotifyPrimer`).
    var askingNotify: Welcome?
    /// I'm here is up: the places around you, or "You made it" at a saved one (`CheckInView`).
    var checkingIn: CheckIn?
    enum CheckIn: Equatable { case here, arrived(Place) }
    /// The empty list's tutorial is what's on screen, not the chosen view.
    var tutorial = false
    /// Testing: `-addURL <link>` opens the save sheet with that link, the way a share arrives.
    var launchURL = TestArgs.string("addURL")
}

/// Thin wrapper: re-runs the query when the app comes back to the foreground
/// after the share extension saved something, so that save shows up.
struct PlacesListView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var refreshID = UUID()
    // Kept out here so a refresh keeps the chosen view and does not run the opening screen again.
    @State private var view: PlacesView = .map
    @State private var started = false
    @State private var screen = Screen()
    /// The extension's last write that this list has seen (`Persistence.lastWrite`).
    @State private var seenWrite = Persistence.lastWrite
    @State private var clock = ScreenClock()

    var body: some View {
        PlacesContent(view: $view, started: $started, screen: screen)
            .id(refreshID)
            .onChange(of: scenePhase) { old, phase in
                // Only a real return from the background (share extension, other apps).
                // Dialogs and menus pass through .inactive and must not reset the screen.
                // Back from Instagram (it went through .background, whatever the last step was):
                // if a share landed, the list rebuilds and the tutorial goes; if not, it opens on
                // the Share to… page with a word about it.
                if phase == .background, screen.wentToInstagram { screen.leftForInstagram = true }
                if phase == .active, screen.leftForInstagram {
                    screen.wentToInstagram = false
                    screen.leftForInstagram = false
                    screen.stuck = true
                    screen.tutorialPage = 1
                }
                if phase == .active && old == .background { refreshIfShared() }
            }
            .onChange(of: screen.adding) { _, _ in refreshIfShared() }
            .onChange(of: screen.editing == nil) { _, _ in refreshIfShared() }
            // How the app is used (`Uses`): opens, and the seconds each screen is in front.
            .task { Uses.count("open"); tick() }
            .onChange(of: view) { _, _ in tick() }
            .onChange(of: screen.tutorial) { _, _ in tick() }
            .onChange(of: scenePhase) { old, phase in
                if phase == .active && old == .background { Uses.count("open") }
                tick()
                if phase == .background { Task { await Uses.flush() } }
            }
    }

    private func tick() {
        clock.set(screen.tutorial ? "tutorial" : view.rawValue, running: scenePhase != .background)
    }

    /// Rebuild only for a share that landed meanwhile, and never under an open sheet;
    /// closing the sheet tries again. Each rebuild also re-runs the photo and price passes.
    private func refreshIfShared() {
        guard scenePhase == .active, !screen.adding, screen.editing == nil else { return }
        let last = Persistence.lastWrite
        guard last != seenWrite else { return }
        seenWrite = last
        refreshID = UUID()
    }
}

private struct PlacesContent: View {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Place.createdAt, order: .reverse) private var places: [Place]

    let screen: Screen
    // The screen's state lives in `Screen`; these read like local state.
    private var city: String? { get { screen.city } nonmutating set { screen.city = newValue } }
    private var category: PlaceCategory? { get { screen.category } nonmutating set { screen.category = newValue; screen.subtype = nil } }
    private var subtype: String? { get { screen.subtype } nonmutating set { screen.subtype = newValue } }
    private var adding: Bool { get { screen.adding } nonmutating set { screen.adding = newValue } }
    private var editing: Place? { get { screen.editing } nonmutating set { screen.editing = newValue } }
    private var here: CLLocation? { get { screen.here } nonmutating set { screen.here = newValue } }
    private var launchURL: String? { get { screen.launchURL } nonmutating set { screen.launchURL = newValue } }
    private let settings = Settings.shared
    @State private var notice: String?
    @State private var noticeTask: Task<Void, Never>?

    private func showNotice(_ text: String, seconds: Double = TestArgs.has("-slowNotices") ? 30 : 5) {
        withAnimation(.snappy) { notice = text }
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy) { notice = nil }
        }
    }
    /// Which header picker is open: the web's sheet, not a system Menu.
    @State private var picking: Picking?
    private enum Picking { case city, category }

    // How the selection is shown. Every launch opens on the map of what is near (see start()).
    @Binding var view: PlacesView
    @Binding var started: Bool

    init(view: Binding<PlacesView>, started: Binding<Bool>, screen: Screen) {
        _view = view
        _started = started
        self.screen = screen
    }
    @State private var peek: Place?

    // Removal is deferred behind an "Undo" toast; the row hides at once and
    // is deleted for real when the toast expires.
    @State private var hidden: Set<UUID> = []
    @State private var toast: Place?
    @State private var toastTask: Task<Void, Never>?
    /// The + fans out its choices first; the save sheet opens on one (Sarp, 2026-10-16).
    @State private var fan = false
    @State private var addMode: AddPlaceView.AddMode = .post
    /// The locate button (Sarp, 2026-10-15, as the web): you at town size.
    @State private var goHere = 0
    /// The side the open card came in from: a sideways swipe (+1 next), else 0.
    @State private var arrive = 0
    @State private var locating = false
    /// The map's Been there filter; the list views always show everything (cleared on leaving the map).
    @State private var been: BeenFilter = .all
    /// Where was changed by moving the map (`follow`): the map stays where it is.
    @State private var stayPut = false

    private var labels: [UUID: String] { Grouping.destinationLabels(places) }
    private var shown: [Place] { places.filter { !hidden.contains($0.id) } }

    // Where you are: located on launch for the opening town and the map's frame (fix in `screen.here`).
    @State private var nearMe = NearMe()

    /// Everywhere on the map frames every place, like a saved map in Google Maps (port of the
    /// web, Sarp 2026-10-15: from Copenhagen, the nearest country was Norway with one bakery, and a
    /// tester read it as random). Only places worlds apart (`NearMe.spreadKm`, Japan and Spain) get
    /// one country: the one with most places. The others are a zoom out away.
    private var countries: [(name: String, places: [Place])] {
        Dictionary(grouping: visible) { CountryName.english($0.country) ?? "Elsewhere" }
            .map { (name: $0.key, places: $0.value) }
            .sorted { $0.places.count != $1.places.count ? $0.places.count > $1.places.count : $0.name < $1.name }
    }
    private var framed: (name: String, places: [Place])? {
        guard city == nil else { return nil }
        guard NearMe.spread(visible.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }) > NearMe.spreadKm else { return nil }
        let groups = countries
        return groups.count > 1 ? groups.first : nil
    }

    /// The Where·What selection before the map's Been there filter: what the map frames, so a city
    /// with nothing under the filter is still flown to (Sarp, 2026-11-24: picking Amsterdam or
    /// Honolulu left the map where it was).
    private var selection: [Place] {
        let labels = labels
        return shown.filter { p in
            (city == nil || labels[p.id] == city) && (category == nil || p.category == category) && (subtype == nil || p.subtypeRaw == subtype)
        }
    }

    private var visible: [Place] {
        let labels = labels
        return shown.filter { p in
            (city == nil || labels[p.id] == city) && (category == nil || p.category == category) && (subtype == nil || p.subtypeRaw == subtype)
                && (view != .map || been.keeps(p))
        }
    }

    var body: some View { lifecycle(layout) }

    private var layout: some View {
        ZStack(alignment: .bottom) {
            // Only the save sheet follows the keyboard. The map, the bar and the
            // toasts behind its dim stay put; them resizing too made the sheet jump.
            page(view)
                .ignoresSafeArea(.keyboard)

            VStack(spacing: 10) {
                importPill
                if let notice {
                    Text(notice)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, 20)
                        .transition(.fromBottom(reduceMotion: reduceMotion))
                }
                if let toast {
                    undoToast(toast)
                        .transition(.fromBottom(reduceMotion: reduceMotion))
                }
                // One row: the view pill centred, the round + at the right edge (drawn
                // in an overlay above the save sheet, so it can turn into its ×).
                ZStack {
                    if !shown.isEmpty {
                        ViewSwitch(view: $view, been: $been)
                            .opacity(pillHidden ? 0 : 1)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 56)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                .background(bottomFade, alignment: .top)
            }
            .animation(.snappy, value: toast?.id)
            .animation(.snappy, value: peek?.id)
            .ignoresSafeArea(.keyboard)
        }
        .overlay {
            // Presented like the web (and the share extension): a dimmed backdrop
            // and a fixed-height card floating 12pt off the edges. Not a system
            // sheet — that one is edge to edge and adds its own chrome.
            if adding || editing != nil {
                FloatingSheet(onClose: { adding = false; editing = nil }) {
                    if let place = editing {
                        AddPlaceView(editing: place, onFinish: { editing = nil })
                    } else {
                        newPlaceSheet
                    }
                }
            }
        }
        .overlay {
            if let asking = screen.askingVisit {
                FloatingSheet(onClose: { screen.askingVisit = nil }) {
                    VisitAskSheet(places: asking) { screen.askingVisit = nil }
                }
            }
        }
        .animation(.snappy(duration: 0.3), value: screen.askingVisit?.map(\.id))
        .overlay {
            if let checking = screen.checkingIn {
                FloatingSheet(onClose: { screen.checkingIn = nil }) {
                    CheckInView(arrived: { if case .arrived(let p) = checking { return p } else { return nil } }(),
                                locate: { await nearMe.locatePrecisely() },
                                quick: { nearMe.recent() },
                                onClose: { screen.checkingIn = nil })
                }
            }
        }
        .animation(.snappy(duration: 0.3), value: screen.checkingIn)
        .overlay(alignment: .bottom) {
            if let peek {
                PeekCardView(
                    place: peek,
                    onClose: { withAnimation(.snappy) { self.peek = nil } },
                    onEdit: { self.peek = nil; editing = peek },
                    onDelete: { self.peek = nil; remove(peek) },
                    onStep: visible.count > 1 ? { step(from: peek, by: $0) } : nil,
                    arrive: arrive,
                    // The phone's fix of the last ten minutes, else the one from opening.
                    here: nearMe.recent(maxAge: 600) ?? here
                )
                .id(peek.id)
                // Pulse's "come back to find something": a place opened from the map, list or tiles.
                .onAppear { Uses.count("place.open") }
            }
        }
        .animation(.snappy, value: peek?.id)
        .overlay(alignment: .bottomTrailing) {
            // Its own glass circle beside the view pill, as on the web; not a tab
            // bar item (the system TabView of build 6+ merged them, Sarp disliked it).
            // The empty list has its own "Paste a link", so no + there, only the ×.
            plusLayer
        }
        .overlay(alignment: .bottomLeading) {
            // The locator alone at the left end of the bottom row (Sarp, 2026-11-24), level with the
            // pill and the +. Not over a toast: it covered Undo (2026-10-17).
            if view == .map, !shown.isEmpty, !adding, !fan, editing == nil, peek == nil, toast == nil, notice == nil,
               screen.askingVisit == nil, screen.checkingIn == nil {
                locateButton.transition(.opacity)
            }
        }
        .overlay { picker }
        .animation(.snappy(duration: 0.25), value: picking)
        // The buddy menu over everything, the bottom bar and the + too.
        .overlay { BuddyVeil() }
        .animation(.snappy, value: notice)
        .sheet(isPresented: Bindable(settings).showingSheet) { SettingsSheet() }
        .sheet(isPresented: Bindable(settings).showingBeenThere) { BeenThereSheet() }
        .sheet(isPresented: Bindable(settings).showingImport, onDismiss: clearImportLink, content: importSheet)
        .sheet(item: Bindable(settings).webPage) { WebPageView(page: $0).ignoresSafeArea() }
        .onAppear { if TestArgs.string("importURL") != nil { settings.showingImport = true } }
        .fullScreenCover(isPresented: Bindable(settings).showingTutorial) {
            TutorialCover()
                .preferredColorScheme(settings.appearance.scheme)
        }
        .fullScreenCover(item: Bindable(screen).askingNotify, onDismiss: { Task { await Nudges.refresh(places: shown, labels: labels) } }) { w in
            NotifyPrimer(welcome: w) {
                Task {
                    await Nudges.ask()
                    screen.askingNotify = nil
                }
            }
            .preferredColorScheme(settings.appearance.scheme)
        }
        .fullScreenCover(isPresented: Bindable(screen).askingLocation, onDismiss: { Task { await goHere() } }) {
            LocationPrimer(places: Array(shown.prefix(2))) { screen.askingLocation = false }
                .preferredColorScheme(settings.appearance.scheme)
        }
        .confirmationDialog("Open directions in", isPresented: Bindable(settings).choosingOpen, titleVisibility: .visible) {
            ForEach(Settings.MapsApp.allCases, id: \.self) { app in
                Button(app.label) {
                    settings.pick(app)
                    showNotice("Saved \(app.label) as your default. You can change it anytime in Settings, top right.")
                }
            }
        }
        .animation(.snappy(duration: 0.3), value: adding)
        .animation(.snappy(duration: 0.3), value: editing?.id)
    }

    /// Launch work and what follows a change, apart from the layout: one chain was too long to type-check.
    private func lifecycle(_ content: some View) -> some View {
        content
        .task {
            // No web import: the web list is Sarp's, and every install starts empty.
            if launchURL != nil { adding = true }
            checkInIfAsked()
            showCity(settings.openCity)
            ListImport.shared.resume(context: context)
            start()
            askIfDue()
            // Save reports the share extension couldn't send before it closed.
            Task { await SaveReport.flush() }
            Task { await Uses.flush() }
            await PhotoRetry.run(in: context)
            await PriceLookup.run(in: context)
            await EnglishNames.run(in: context)
        }
        .onChange(of: places.isEmpty) { _, _ in start() }
        .onChange(of: Launch.shared.splashDone) { _, _ in start() }
        .onChange(of: city) { _, _ in
            category = nil
            peek = nil
        }
        .onChange(of: category) { _, _ in peek = nil }
        // A place waiting behind the Undo toast is gone as far as a new save is
        // concerned: otherwise a new post could join it and be deleted with it.
        .onChange(of: adding) { _, open in
            if open { commitPending() } else {
                settings.searchName = nil
                askIfDue()
                askNotifyIfDue()
                Task { await Nudges.refresh(places: shown, labels: labels) }
                // A typed name or a check-in has no post: its photo comes from Google now, not next launch.
                Task { await PhotoRetry.run(in: context) }
            }
        }
        // A tapped welcome notification: the map of that city.
        .onChange(of: settings.openCity) { _, c in showCity(c) }
        // The import review's Search: its sheet has gone, the save sheet opens with the name.
        .onChange(of: settings.searchName) { _, name in if name != nil { adding = true } }
        .onChange(of: editing == nil) { _, closed in if !closed { commitPending() } }
        .onChange(of: places.count) { _, _ in askIfDue() }
        .onChange(of: view) { _, v in
            peek = nil
            if v != .map { been = .all }
        }
        .onReceive(NotificationCenter.default.publisher(for: CheckInRequest.notification)) { _ in checkInIfAsked() }
        // A row on the Timeline page: its card, once the sheet has gone.
        .onChange(of: settings.openPlace) { _, p in
            guard let p else { return }
            settings.openPlace = nil
            Task {
                try? await Task.sleep(for: .seconds(0.35))
                withAnimation(.snappy) { peek = p }
            }
        }
        .onDisappear { commitPending() }
        // Leaving the app stops the Undo timer: off to Instagram to share the post again, the place was
        // still there and the share said "Already in Vicolo" (Sarp, 2026-10-16). Gone means gone.
        .onChange(of: scenePhase) { old, phase in
            if phase == .background {
                commitPending()
                Task { await Nudges.refresh(places: shown, labels: labels) }
            }
            // A list import started here or from the share sheet: follow it again.
            if phase == .active { ListImport.shared.resume(context: context); checkInIfAsked() }
            if phase == .active, old == .background {
                askVisitIfDue(); prefetchAround()
                // Saves the share extension made by name wait for a photo too.
                Task { await PhotoRetry.run(in: context) }
            }
        }
    }

    // MARK: - Opening screen

    /// The map of the town you're in (Sarp, 2026-10-09: no "Near me" row; it just opens
    /// on Barcelona in Barcelona): the Where row of your nearest place within `NearMe.km`.
    /// Offline → the list of everything. No location, or nothing within reach → the map
    /// of everything. Whatever was picked meanwhile wins. Once per launch, once there is a list and the splash is
    /// over. Location is asked here only from `NearMe.askAfter` places on (Sarp,
    /// 2026-10-05, two since 2026-10-15), and only after `LocationPrimer`; before that
    /// the map of everything opens, no question.
    private func start() {
        guard !started, !places.isEmpty, Launch.shared.splashDone else { return }
        started = true
        let toList = { if view == .map { view = .list } }
        Task {
            guard await NearMe.online() else { return toList() }
            // Not asked yet with a small list, or refused: the map of everything.
            switch nearMe.onOpen(placeCount: places.count) {
            case .locate: await goHere()
            case .ask: askIfDue()
            case .wait, .refused: break
            }
            askVisitIfDue()
            await Nudges.refresh(places: shown, labels: labels)
            askNotifyIfDue()
        }
    }

    /// A welcome notification tapped (`Welcome`): the map of its Where row, over whatever was picked.
    private func showCity(_ c: String?) {
        guard let c else { return }
        settings.openCity = nil
        guard labels.values.contains(c) else { return }
        peek = nil
        category = nil
        city = c
        view = .map
    }

    /// The notification primer (`NotifyPrimer`): the first time a city other than home has
    /// `Welcome.minPlaces`, location already allowed, notifications never asked. After a save, or on
    /// open; never over a sheet or another question.
    private func askNotifyIfDue() {
        let busy = { adding || editing != nil || screen.askingLocation || screen.askingVisit != nil || screen.checkingIn != nil
            || screen.askingNotify != nil || settings.showingSheet || settings.showingBeenThere || settings.showingImport || settings.showingMenu
            || settings.showingTutorial || settings.webPage != nil }
        guard started, !busy() else { return }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !busy(), scenePhase == .active, let w = await Nudges.cityToAsk(places: shown, labels: labels) else { return }
            Nudges.markAsked()
            screen.askingNotify = w
        }
    }

    /// "Been to any of these?" (`AskVisit`, Sarp 2026-10-26): on open and back from the background, never
    /// over a sheet or the location question. Showing it is the ask: each row is stamped then, answered or not.
    private func askVisitIfDue() {
        let busy = { adding || editing != nil || screen.askingLocation || screen.askingVisit != nil || screen.checkingIn != nil || screen.askingNotify != nil || settings.showingSheet
            || settings.showingBeenThere || settings.showingImport || settings.showingMenu || settings.showingTutorial
            || settings.webPage != nil || shown.isEmpty }
        guard started, !busy() else { return }
        Task {
            try? await Task.sleep(for: .seconds(0.8))
            guard !busy(), scenePhase == .active else { return }
            // Standing in a saved place beats every other question.
            if let p = await arrivedAt(), !busy() {
                Arrived.mark(p)
                screen.checkingIn = .arrived(p)
                return
            }
            guard !AskVisit.askedRecently() else { return }
            // Only about places where you are (Sarp, 2026-12-15): no fix, no question.
            guard nearMe.onOpen(placeCount: places.count) == .locate, let fix = await nearMe.locate(), !busy() else { return }
            let due = AskVisit.due(places, near: fix)
            guard !due.isEmpty else { return }
            for p in due { p.askedAt = .now; p.askCount += 1 }
            try? context.save()
            AskVisit.markAsked()
            screen.askingVisit = due
        }
    }

    /// Where you are, and the town of your nearest place as the Where row.
    private func goHere() async {
        guard let fix = await nearMe.locate() else { return }
        here = fix
        let nearest = shown
            .map { ($0, fix.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))) }
            .filter { $0.1 <= NearMe.km * 1000 }
            .min { $0.1 < $1.1 }?.0
        if let nearest, let town = labels[nearest.id] {
            HomeTown.saw(town)
            if city == nil { city = town }
        }
    }

    /// A Want to go place you are standing in (within `Arrived.meters`), not shown today yet. Only with
    /// location already allowed; a rough fix first, the precise one only when a saved place is near.
    private func arrivedAt() async -> Place? {
        guard nearMe.onOpen(placeCount: places.count) == .locate else { return nil }
        let waiting = shown.filter { $0.visitedAt == nil && !Arrived.shownToday($0) }
        guard !waiting.isEmpty, let rough = await nearMe.locate() else { return nil }
        let close = { (fix: CLLocation, m: Double) in
            waiting.map { ($0, fix.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))) }
                .filter { $0.1 <= m }.min { $0.1 < $1.1 }?.0
        }
        guard close(rough, 1500) != nil, let fine = await nearMe.locatePrecisely() else { return nil }
        return close(fine, Arrived.meters + min(fine.horizontalAccuracy, 50))
    }

    /// The places around you, fetched ahead of Check in (`Around`): from the phone's last fix when it's
    /// fresh, else a new one. Only with location already allowed; never asks.
    private func prefetchAround() {
        guard nearMe.onOpen(placeCount: places.count) == .locate else { return }
        if let l = nearMe.recent() { return Around.prefetch(l) }
        Task { _ = await nearMe.locatePrecisely() }  // the fix prefetches by itself (`NearMe.finish`)
    }

    /// The Lock Screen / Control Center button and the Shortcuts action open the app on I'm here.
    private func checkInIfAsked() {
        guard CheckInRequest.take() else { return }
        adding = false
        editing = nil
        peek = nil
        screen.askingVisit = nil
        screen.checkingIn = .here
    }

    /// `LocationPrimer` once the list has reached `NearMe.askAfter` places and location was
    /// never asked: on open, after an in-app save once its success card has gone, or back
    /// from a share. Never over a sheet; a moment's pause so it doesn't snap in.
    private func askIfDue() {
        let busy = { adding || editing != nil || screen.askingLocation || settings.showingSheet
            || settings.showingBeenThere || settings.showingImport || settings.showingMenu || settings.showingTutorial
            || settings.webPage != nil }
        guard started, !busy(), nearMe.onOpen(placeCount: places.count) == .ask else { return }
        Task {
            try? await Task.sleep(for: .seconds(0.6))
            guard !busy(), scenePhase == .active else { return }
            screen.askingLocation = true
        }
    }

    // MARK: - Content: map, list, or tiles

    /// The map runs under the status bar and the home indicator, the bars float on it (Sarp,
    /// 2026-11-24): no background band at the top, the filters one glass pill, the buddy alone.
    @ViewBuilder
    private func page(_ v: PlacesView) -> some View {
        Group {
            if v == .map, !shown.isEmpty {
                ZStack(alignment: .top) {
                    content(v).ignoresSafeArea()
                    header.padding(.horizontal, 16)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .padding(.horizontal, shown.isEmpty ? 20 : 16)
                        .padding(.bottom, 12)
                    content(v)
                }
            }
        }
        .background(shown.isEmpty ? Tutorial.background : Color(.systemGroupedBackground))
        .onChange(of: shown.isEmpty, initial: true) { _, empty in screen.tutorial = empty }
    }

    @ViewBuilder
    private func content(_ v: PlacesView) -> some View {
        if shown.isEmpty {
            EmptyTutorial(
                page: Bindable(screen).tutorialPage,
                stuck: Bindable(screen).stuck,
                onInstagram: { screen.wentToInstagram = true },
                onPaste: { link in
                    screen.stuck = false
                    screen.launchURL = link
                    adding = true
                }
            )
                .ignoresSafeArea(.keyboard)
        } else if v == .map {
            PlacesMapView(places: visible, selected: $peek, focus: framed?.places ?? (been == .all ? nil : selection), here: here, goHere: goHere,
                          stayPut: stayPut, onSettle: follow)
        } else if visible.isEmpty {
            ScrollView { noMatchState }
        } else if v == .list {
            ScrollView {
                PlaceListView(
                    places: visible,
                    selected: $peek,
                    hideCategory: category != nil,
                    hideCity: { city != nil && $0.city == city },
                    here: here
                )
                .padding(.bottom, 160)
            }
        } else {
            ScrollView {
                PlaceTilesView(places: visible, selected: $peek)
                    .padding(.bottom, 160)
            }
        }
    }

    /// The card's sideways swipe: the next or previous place of what's shown, newest saved first
    /// like the list, round from the last to the first. The map follows it (PlacesMapView).
    private func step(from place: Place, by dir: Int) {
        let order = visible
        guard order.count > 1 else { return }
        let i = order.firstIndex(where: { $0.id == place.id }) ?? 0
        let next = order[(i + dir + order.count) % order.count]
        arrive = dir
        withAnimation(.snappy) { peek = next }
        // Only its arrival comes from the side: a card opened later rises from below again.
        Task { try? await Task.sleep(for: .seconds(0.5)); if peek?.id == next.id { arrive = 0 } }
    }

    // MARK: - Remove / undo

    private func remove(_ place: Place) {
        commitPending()
        hidden.insert(place.id)
        toast = place
        toastTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            commit(place)
        }
    }

    private func undo() {
        guard let place = toast else { return }
        toastTask?.cancel()
        toastTask = nil
        hidden.remove(place.id)
        toast = nil
    }

    private func commit(_ place: Place) {
        // Your photos of it go with it: they are files, not part of the row.
        for name in place.visits.flatMap(\.photos) { VisitPhotos.remove(name) }
        context.delete(place)
        try? context.save()
        hidden.remove(place.id)
        if toast?.id == place.id { toast = nil }
    }

    private func commitPending() {
        guard let place = toast else { return }
        toastTask?.cancel()
        commit(place)
    }

    private func undoToast(_ place: Place) -> some View {
        HStack(spacing: 12) {
            Text("Removed \(place.name)").lineLimit(1)
            Spacer(minLength: 0)
            Button("Undo", action: undo)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(red: 1, green: 0.8, blue: 0.3))
        }
        .font(.subheadline)
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 20)
    }

    // MARK: - Header: "Barcelona ▾  Restaurants ▾"

    private var destinations: [(String, Int)] {
        let labels = labels
        var counts: [String: Int] = [:]
        for p in shown { if let l = labels[p.id] { counts[l, default: 0] += 1 } }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
    }

    private var scoped: [Place] {
        let labels = labels
        return city == nil ? shown : shown.filter { labels[$0.id] == city }
    }

    private var categories: [(PlaceCategory, Int)] {
        let scoped = scoped
        var counts: [PlaceCategory: Int] = [:]
        for p in scoped { counts[p.category, default: 0] += 1 }
        return PlaceCategory.allCases.compactMap { c in counts[c].map { (c, $0) } }
    }

    @ViewBuilder
    private var header: some View {
        if shown.isEmpty {
            // Settings (appearance, directions) are reachable before the first save too.
            HStack(alignment: .firstTextBaseline) {
                Text("Vicolo").font(.title.weight(.semibold))
                Spacer(minLength: 0)
                BuddyMenu()
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 8 }
            }
            .padding(.top, 12)
        } else if dynamicTypeSize.isAccessibilitySize {
            // The largest text sizes: Where above What, or both shrank to "Every… E".
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    whereButton
                    whatButton
                }
                Spacer(minLength: 0)
                BuddyMenu()
            }
            .padding(.top, 12)
        } else {
            HStack(spacing: 10) {
                // The pill fits its words: an empty stretch after "Bars" read as missing something (Sarp, 2026-11-24).
                HStack(spacing: 14) {
                    whereButton.layoutPriority(1)
                    whatButton
                }
                .padding(.horizontal, 18)
                .frame(height: 48)
                .modifier(FilterPillLook())
                .animation(.snappy, value: city)
                .animation(.snappy, value: whatLabel)
                Spacer(minLength: 0)
                BuddyMenu()
            }
            .padding(.top, 4)
        }
    }

    private var whatLabel: String { subtype.map { Subtypes.label($0) + "s" } ?? category?.plural ?? "Everything" }

    private var whereButton: some View {
        Button { picking = .city } label: {
            headerLabel(city ?? "Everywhere", muted: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Where: \(city ?? "Everywhere")")
    }

    private var whatButton: some View {
        Button { picking = .category } label: {
            headerLabel(whatLabel, muted: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("What: \(whatLabel)")
    }

    @ViewBuilder
    private var picker: some View {
        switch picking {
        case .city: FilterPicker(title: "Where", options: whereOptions, onClose: { picking = nil })
        case .category: FilterPicker(title: "What", options: whatOptions, onClose: { picking = nil })
        case nil: EmptyView()
        }
    }

    private var whereOptions: [FilterPicker.Option] {
        var options: [FilterPicker.Option] = [
            FilterPicker.Option(id: "everywhere", label: "Everywhere", count: shown.count, selected: city == nil) { pick { city = nil } },
        ]
        for (name, count) in destinations {
            options.append(FilterPicker.Option(id: "city-\(name)", label: name, count: count, selected: city == name) { pick { city = name } })
        }
        return options
    }

    private var whatOptions: [FilterPicker.Option] {
        let total = categories.reduce(0) { $0 + $1.1 }
        var options: [FilterPicker.Option] = [
            FilterPicker.Option(id: "everything", label: "Everything", count: total, selected: category == nil) { pick { category = nil } },
        ]
        let scoped = scoped
        for (cat, count) in categories {
            options.append(FilterPicker.Option(id: cat.rawValue, label: cat.plural, count: count, selected: category == cat && subtype == nil) { pick { category = cat } })
            for s in Subtypes.of(scoped, in: cat) {
                options.append(FilterPicker.Option(id: "\(cat.rawValue)/\(s.type)", label: s.label, count: s.count, sub: true, selected: subtype == s.type) { pick { category = cat; subtype = s.type } })
            }
        }
        return options
    }

    private func pick(_ change: () -> Void) {
        change()
        picking = nil
    }

    private func headerLabel(_ text: String, muted: Bool) -> some View {
        // In the glass pill: smaller than the old title; the big type stays for accessibility sizes.
        let pill = !shown.isEmpty && !dynamicTypeSize.isAccessibilitySize
        return headerText(text, muted: muted, font: pill ? .title3.weight(.semibold) : .title.weight(.semibold))
    }

    private func headerText(_ text: String, muted: Bool, font: Font) -> some View {
        HStack(spacing: 4) {
            Text(text).lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.footnote.weight(.bold))
                .opacity(0.6)
        }
        // Scales down a little before truncating, so the buddy button fits beside it.
        .font(font)
        .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.6 : 0.8)
        .foregroundStyle(muted ? Color.secondary : Color.primary)
        .layoutPriority(muted ? 0 : 1)
    }

    /// Places exist, but not for this Where · What. The cup for cafés, else the elephant.
    private var noMatchState: some View {
        VStack(spacing: 0) {
            Image(category == .cafe ? "BrandCoffee" : "ElephantResin")
                .resizable()
                .scaledToFit()
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            Text("No places here yet")
                .font(.headline)
                .padding(.top, 16)
            Text("Try another area or clear your filters.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
            Button("Show all places") { city = nil; category = nil }
                .font(.subheadline.weight(.medium))
                .underline()
                .foregroundStyle(Color(.label))
                .frame(minHeight: 44)
                .padding(.horizontal, 16)
                .padding(.top, 4)
        }
        .frame(maxWidth: 280)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 40)
    }

    /// The view pill steps aside for the save sheet and the + menu.
    private var pillHidden: Bool { adding || fan }

    /// A list import on the server (Sarp, 2026-10-19): the count while it runs, then "ready"
    /// until the review is opened. Tap opens the import.
    @ViewBuilder
    private var importPill: some View {
        let imports = ListImport.shared
        if imports.showsPill, let job = imports.job, !adding, editing == nil {
            Button { settings.showingImport = true } label: {
                HStack(spacing: 8) {
                    if job.ready {
                        Image(systemName: "checkmark.circle.fill")
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text(job.ready
                         ? "\(job.title ?? "Your list") is ready to review"
                         : "Importing \(job.title ?? "your list")… \(job.done)/\(job.total)")
                        .lineLimit(1)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .transition(.fromBottom(reduceMotion: reduceMotion))
        }
    }

    private func importSheet() -> ImportView { ImportView(initialLink: settings.importLink) }
    private func clearImportLink() { settings.importLink = nil }

    /// The + menu under the +, so the + can close it.
    private var plusLayer: some View {
        ZStack(alignment: .bottomTrailing) {
            addMenu
            VStack(alignment: .trailing, spacing: 12) {
                if peek == nil && (adding || editing != nil || !shown.isEmpty) { plusButton }
            }
        }
    }

    /// Round arrow at the bottom left, like Google Maps: frames you and your surroundings. Location not
    /// asked yet → this tap is the ask, at any list size (the person asked for it).
    private var locateButton: some View {
        Button {
            guard !locating else { return }
            locating = true
            Task {
                defer { locating = false }
                if let fix = await nearMe.locate() {
                    here = fix
                    goHere += 1
                } else {
                    showNotice("Location is off for Vicolo. Turn it on in Settings → Vicolo → Location to see where you are.")
                }
            }
        } label: {
            Image(systemName: "location.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color(red: 0.10, green: 0.45, blue: 0.91))
                .symbolEffect(.pulse, isActive: locating)
                .frame(width: 48, height: 48)
                .modifier(LocateLook())
        }
        .buttonStyle(PressSpring())
        .accessibilityLabel("Show where I am")
        .padding(.leading, 20)
        .padding(.bottom, 12)
    }


    /// The map was moved off the chosen town (Sarp, 2026-11-24: Paris picked, scrolled to Barcelona,
    /// nothing showed): once none of its places are in view, Where becomes the town most of what's in
    /// view belongs to, without moving the map. Keeps What when that town has some; else Everything.
    private func follow(_ region: MKCoordinateRegion) {
        guard let city, view == .map, framed == nil, !selection.contains(where: { PlacesMapView.contains(region, $0.coordinate) }) else { return }
        let labels = labels
        let inView = shown.filter { PlacesMapView.contains(region, $0.coordinate) }
        let fits = inView.filter { (category == nil || $0.category == category) && (subtype == nil || $0.subtypeRaw == subtype) }
        let pool = fits.isEmpty ? inView : fits
        guard let town = Dictionary(grouping: pool, by: { labels[$0.id] ?? "" })
            .filter({ !$0.key.isEmpty && $0.key != city })
            .max(by: { $0.value.count < $1.value.count })?.key else { return }
        stayPut = true
        withAnimation(.snappy) {
            screen.city = town
            if fits.isEmpty { category = nil; subtype = nil }
        }
        Task { try? await Task.sleep(for: .seconds(0.3)); stayPut = false }
    }

    private var addMenu: AddMenu {
        AddMenu(open: fan, onClose: { fan = false }, onPick: pick)
    }

    private func pick(_ mode: AddPlaceView.AddMode) {
        fan = false
        if mode == .here { screen.checkingIn = .here; return }
        addMode = mode
        adding = true
    }

    private var newPlaceSheet: AddPlaceView {
        AddPlaceView(initialURL: launchURL, initialName: settings.searchName,
                     onFinish: { adding = false; launchURL = nil; settings.searchName = nil },
                     mode: launchURL == nil ? addMode : .post, onList: handOff, here: here, locate: { await nearMe.locatePrecisely() })
    }

    /// A Google Maps list pasted into the save sheet: Import reads it.
    private func handOff(_ link: String) {
        adding = false
        launchURL = nil
        settings.importLink = link
        settings.showingImport = true
    }

    /// Round +, springs on press, turns into × while the save sheet is open and closes it.
    private var plusButton: some View {
        Button {
            if adding || editing != nil { adding = false; editing = nil } else {
                fan.toggle()
                // Check in is one tap away now: have the places around ready (`Around`).
                if fan { prefetchAround() }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .semibold))
                .rotationEffect(.degrees(adding || editing != nil || fan ? 135 : 0))
                .animation(.motion(.spring(response: 0.35, dampingFraction: 0.55), reduceMotion: reduceMotion), value: adding || fan)
                .modifier(PlusLook())
        }
        .buttonStyle(PressSpring())
        .accessibilityLabel(adding || editing != nil || fan ? "Close" : "Save a place")
        .padding(.trailing, 20)
        .padding(.bottom, 8)
    }

    /// Below iOS 26: a fade so cards don't run into the material pill. On 26+
    /// none: glass needs the content behind it, and the opaque fade made the
    /// pill read as a flat white capsule (Sarp, build 4 on iOS 27).
    @ViewBuilder
    private var bottomFade: some View {
        if #unavailable(iOS 26) { fade }
    }

    private var fade: some View {
        LinearGradient(
            colors: [Color(.systemGroupedBackground).opacity(0), Color(.systemGroupedBackground)],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: 96)
        .offset(y: -24)
        .opacity(view == .map || adding ? 0 : 1)
        .allowsHitTesting(false)
    }
}

/// The save sheet as the web has it: dimmed backdrop, tap outside to close,
/// a fixed-height card 12pt off the edges that rides up with the keyboard.
private struct FloatingSheet<Content: View>: View {
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.4)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)
                .transition(.opacity)
            // The sheet sizes itself: fixed while saving, taller for the success card.
            content()
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.horizontal, 12)
                // Sits above the + (now ×), which stays on top to close it.
                .padding(.bottom, 76)
                .transition(.fromBottom(reduceMotion: reduceMotion))
        }
    }
}

/// The round +: Liquid Glass on iOS 26, matching the view pill (Sarp,
/// 2026-10-01); the web's solid black circle below that.
private struct PlusLook: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .foregroundStyle(Color(.label))
                .frame(width: 56, height: 56)
                .glassEffect(.regular.interactive(), in: .circle)
        } else {
            content
                .foregroundStyle(Color(.systemBackground))
                .frame(width: 56, height: 56)
                .background(Color.primary, in: Circle())
                .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        }
    }
}

/// The Where · What filters as one long pill: Liquid Glass on iOS 26+, a material below.
private struct FilterPillLook: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content.background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.08), radius: 8, y: 2)
        }
    }
}

/// The locate button: a small glass circle on iOS 26+, a white one below.
private struct LocateLook: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content.background(Color(.systemBackground), in: Circle()).shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        }
    }
}

/// The map's Want to go / Been there filter: a long press on the map icon (`ViewSwitch`); not
/// remembered, every launch shows all.
enum BeenFilter: CaseIterable {
    case all, want, been
    var label: String {
        switch self {
        case .all: "All"
        case .want: "Want to go"
        case .been: "Been there"
        }
    }
    var symbol: String {
        switch self {
        case .all: "map"
        case .want: "bookmark"
        case .been: "checkmark.circle"
        }
    }
    /// The small mark on the map icon while a filter is on.
    var badge: String? {
        switch self {
        case .all: nil
        case .want: "bookmark.fill"
        case .been: "checkmark"
        }
    }
    var tint: Color { self == .been ? PlacesMapView.beenGreen : Color(red: 0.85, green: 0.35, blue: 0.19) }
    func keeps(_ p: Place) -> Bool {
        switch self {
        case .all: true
        case .want: p.visitedAt == nil
        case .been: p.visitedAt != nil
        }
    }
}

/// The + press: a quick squash and a springy release.
private struct PressSpring: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.5), value: configuration.isPressed)
    }
}

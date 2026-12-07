import SwiftUI

/// The round elephant button, top right. It opens `BuddyVeil`: the whole screen becomes the menu
/// (Sarp, 2026-12-07, from a screen recording of another app; was a system `Menu`). Settings, Timeline,
/// How to save, Import (while one runs), What's new, Help and Privacy open as their own sheets. No red
/// dot for a new build any more (Sarp, 2026-11-24): the What's new row still says which build is new.
struct BuddyMenu: View {
    private let settings = Settings.shared

    var body: some View {
        Button {
            settings.showingMenu = true
        } label: {
            // Explicit colour: the label otherwise takes the tint, which vanished in dark.
            // The flat Vicolo mark (a template image, so it takes the ink), never the resin one at this size.
            Image("ElephantMark")
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(Color(.label))
                .frame(width: 48, height: 48)
                .modifier(BuddyLook())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Menu")
    }
}

/// The buddy menu, full screen, drawn over everything by the list (`PlacesListView`, last overlay).
/// No panel and so no edge: the app behind blurs (UIKit animates the blur's radius, `VeilBlur`) and
/// washes over in the page colour, densest at the right, the button's side, and thinner to the left.
/// The rows slide in from the right and come into focus, one a moment after another; closing plays
/// it back, then opens what was tapped. A tap off a row or a swipe to the right closes. Web: the same
/// (`BuddyMenu.tsx`, `.vicolo-veil` in globals.css).
struct BuddyVeil: View {
    private let settings = Settings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Drives every transition; `settings.showingMenu` only mounts and unmounts.
    @State private var shown = false

    var body: some View {
        if settings.showingMenu {
            ZStack(alignment: .topTrailing) {
                // UIKit views take touches before SwiftUI gestures see them: the blur takes none,
                // the clear layer above it closes.
                VeilBlur(on: shown)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                LinearGradient(
                    stops: [
                        .init(color: Color(.systemBackground).opacity(0.3), location: 0),
                        .init(color: Color(.systemBackground).opacity(0.6), location: 0.55),
                        .init(color: Color(.systemBackground).opacity(0.85), location: 1),
                    ],
                    startPoint: .leading, endPoint: .trailing
                )
                .ignoresSafeArea()
                .opacity(shown ? 1 : 0)
                .animation(.easeOut(duration: 0.3), value: shown)
                .allowsHitTesting(false)
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { close() }

                rows
                    .padding(.top, 84)
                    .padding(.trailing, 24)
            }
            .gesture(DragGesture(minimumDistance: 20).onEnded { if $0.translation.width > 60 { close() } })
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { close() }
            .onAppear { shown = true }
        }
    }

    private var rows: some View {
        VStack(alignment: .trailing, spacing: 4) {
            row(0, "Settings", "gearshape") { settings.showingSheet = true }
            row(1, "Timeline", "checkmark.circle") { settings.showingBeenThere = true }
            row(2, "How to save", "questionmark.circle") { settings.showingTutorial = true }
            // Importing starts from the + menu (2026-10-16); while a list is being found on the
            // server, or waits for its review, the menu shows it and opens it (Sarp, 2026-10-19).
            if ListImport.shared.active, let job = ListImport.shared.job {
                row(3, "Import", "square.and.arrow.down",
                    note: job.ready ? "\(job.title ?? "Google list"): ready to review" : "\(job.title ?? "Google list"): \(job.done) of \(job.total)") {
                    settings.showingImport = true
                }
            }
            row(4, "What's new", "sparkles", note: settings.changelogIsNew ? "Build \(Settings.build)" : nil) { settings.openChangelog() }
            // The App Store asks for both inside the app (guidelines 1.5 and 5.1.1). Smaller, last.
            Color.clear.frame(height: 18)
            row(5, "Help", "lifepreserver", quiet: true) { settings.webPage = .support }
            row(6, "Privacy", "hand.raised", quiet: true) { settings.webPage = .privacy }
        }
    }

    /// One row: big words, the icon on the button's side, an optional grey line under the words.
    private func row(_ i: Int, _ label: String, _ icon: String, note: String? = nil, quiet: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button {
            close(then: action)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(label)
                        .font(quiet ? .body : .system(size: 28, weight: .medium))
                        .foregroundStyle(quiet ? .secondary : .primary)
                    if let note {
                        Text(note).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Image(systemName: icon)
                    .font(quiet ? .body : .title3)
                    .foregroundStyle(quiet ? .secondary : .primary)
                    .frame(width: 28)
            }
            .padding(.vertical, quiet ? 6 : 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(shown ? 1 : 0)
        .offset(x: shown || reduceMotion ? 0 : 40)
        .blur(radius: shown || reduceMotion ? 0 : 6)
        .animation(.spring(duration: 0.42, bounce: 0).delay(shown ? Double(i) * 0.025 : 0), value: shown)
    }

    /// Plays the opening back, then unmounts and opens what was tapped (a sheet raised over a
    /// fading veil looked like two things at once).
    private func close(then action: (() -> Void)? = nil) {
        guard shown else { return }
        shown = false
        Task {
            try? await Task.sleep(for: .milliseconds(320))
            settings.showingMenu = false
            action?()
        }
    }
}

/// A blur over whatever is beneath, whose radius UIKit animates from none to full and back: a
/// SwiftUI `.blur` doesn't reach the MapKit map, and a material only fades in, it doesn't ramp.
private struct VeilBlur: UIViewRepresentable {
    let on: Bool

    func makeUIView(context: Context) -> UIVisualEffectView { UIVisualEffectView(effect: nil) }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        let target: UIVisualEffect? = on ? UIBlurEffect(style: .systemUltraThinMaterial) : nil
        guard (view.effect == nil) != (target == nil) else { return }
        UIView.animate(withDuration: on ? 0.34 : 0.3, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            view.effect = target
        }
    }
}

/// A glass circle on iOS 26+, standing alone over the map like the + (Sarp, 2026-11-24); a grey fill below.
private struct BuddyLook: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content.background(Color(.tertiarySystemFill), in: Circle())
        }
    }
}

/// Per-device settings: the web's SettingsSheet, as a native half sheet.
/// Presented from the list's root (the header redraws, and took the sheet with it).
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let settings = Settings.shared
    /// Save reports and usage counts (`SaveReport.sharing`), on unless turned off. The App Group
    /// store, so the share extension reads the same switch.
    @AppStorage(SaveReport.sharingKey, store: UserDefaults(suiteName: Persistence.appGroup)) private var sharing = true
    /// Welcome to a city (`Nudges`); written again on the next open when turned back on.
    @AppStorage(Nudges.welcomeKey) private var welcome = true

    /// "1.0 (8)", from the bundle, so it can't go stale.
    private static let version: String = {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Appearance", selection: Bindable(settings).appearance) {
                        ForEach(Settings.Appearance.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("System follows your phone.")
                }
                Section {
                    Picker("Directions", selection: Bindable(settings).mapsApp) {
                        Text("Ask").tag(Settings.MapsApp?.none)
                        ForEach(Settings.MapsApp.allCases, id: \.self) { Text($0.label).tag(Settings.MapsApp?.some($0)) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Directions")
                } footer: {
                    Text("Which app opens when you tap Directions on a place.")
                }
                Section {
                    Toggle("Welcome to a city", isOn: $welcome)
                        .onChange(of: welcome) { _, on in if !on { Task { await Nudges.removeAll(prefix: "welcome.") } } }
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("When you arrive in a city where you saved \(Welcome.minPlaces) places or more. Two notifications a week at most.")
                }
                // Guideline 5.1.1 (ii): anonymous usage data still needs a way to say no.
                Section {
                    Toggle("Help improve Vicolo", isOn: $sharing)
                        .onChange(of: sharing) { _, on in if !on { SaveReport.dropPending() } }
                } footer: {
                    Text("Sends how each save went (the link and the place found) and how often each view is used. Never your name, your list or where you are.")
                }
                Section {
                    HStack(spacing: 12) {
                        Image("ElephantResin")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 48, height: 48)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Vicolo").font(.subheadline.weight(.medium))
                            Text("A little collection of places.").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text(Self.version).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        // The sheet sits outside the app's root, so it takes the chosen appearance itself.
        .preferredColorScheme(settings.appearance.scheme)
    }
}

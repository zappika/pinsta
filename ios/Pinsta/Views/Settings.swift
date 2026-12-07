import SwiftUI
import MapKit

/// Small per-device preferences, stored in UserDefaults. Port of the web's
/// lib/directions.ts and lib/theme.ts.
@Observable
final class Settings {
    static let shared = Settings()

    enum MapsApp: String, CaseIterable { case apple, google
        var label: String { self == .apple ? "Apple Maps" : "Google Maps" }
    }
    enum Appearance: String, CaseIterable { case system, light, dark
        var label: String { rawValue.capitalized }
        var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
    }

    var mapsApp: MapsApp? {
        didSet { UserDefaults.standard.set(mapsApp?.rawValue, forKey: "vicolo.maps") }
    }
    var appearance: Appearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "vicolo.theme") }
    }

    /// Set when Directions is tapped with no default yet: the chooser opens for this place.
    var choosingFor: Place?
    var choosingOpen = false
    /// The buddy menu itself, full screen (`BuddyVeil`).
    var showingMenu = false
    /// The Settings sheet (buddy menu → Settings).
    var showingSheet = false
    /// The share tutorial on demand (buddy menu → How to save), over a full list too.
    var showingTutorial = false
    /// Buddy menu → Been there.
    var showingBeenThere = false
    /// A place tapped on the Been there page: the sheet closes and the list opens its card.
    var openPlace: Place?
    /// A tapped welcome notification (`Welcome`): the map of that Where row.
    var openCity: String?
    var showingImport = false
    /// A list link from the save sheet, for ImportView to read.
    var importLink: String?
    /// The import review's Search on a place it couldn't find: the save sheet opens with this name.
    var searchName: String?
    /// Buddy menu → What's new, Help or Privacy, in Safari's sheet.
    var webPage: WebPage?

    /// The installed build, from the bundle.
    static let build = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    /// The build whose What's new was last opened. An installed build newer than it puts a dot
    /// on the menu button until What's new is opened (fresh installs too: it's all new to them).
    var seenChangelogBuild: Int {
        didSet { UserDefaults.standard.set(seenChangelogBuild, forKey: "vicolo.seenChangelog") }
    }
    var changelogIsNew: Bool { seenChangelogBuild < Self.build }

    func openChangelog() {
        seenChangelogBuild = Self.build
        webPage = .changelog
    }

    private init() {
        mapsApp = UserDefaults.standard.string(forKey: "vicolo.maps").flatMap(MapsApp.init(rawValue:))
        appearance = UserDefaults.standard.string(forKey: "vicolo.theme").flatMap(Appearance.init(rawValue:)) ?? .system
        seenChangelogBuild = UserDefaults.standard.integer(forKey: "vicolo.seenChangelog")
    }

    /// The card's Directions button: open straight away, or ask first.
    func directions(to place: Place) {
        Uses.count("directions")
        if let app = mapsApp { open(place, in: app) } else { choosingFor = place; choosingOpen = true }
    }

    func pick(_ app: MapsApp) {
        mapsApp = app
        if let place = choosingFor { open(place, in: app) }
        choosingFor = nil
        choosingOpen = false
    }

    func open(_ place: Place, in app: MapsApp) {
        switch app {
        case .apple:
            let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)))
            item.name = place.name
            item.openInMaps()
        case .google:
            // The name alone may find the wrong venue. A saved Google ID is
            // exact; native MapKit saves have no ID, so use their coordinates.
            // Maps URLs open the Google Maps app when installed, or the browser.
            var url = URLComponents(string: "https://www.google.com/maps/search/")!
            url.queryItems = [
                URLQueryItem(name: "api", value: "1"),
                URLQueryItem(name: "query", value: place.googlePlaceID == nil
                    ? "\(place.latitude),\(place.longitude)" : place.name),
            ]
            if let id = place.googlePlaceID { url.queryItems?.append(URLQueryItem(name: "query_place_id", value: id)) }
            if let link = url.url { UIApplication.shared.open(link) }
        }
    }
}

import Foundation
import MapKit

/// A candidate from MapKit search — the native replacement for Google Places.
struct PlaceCandidate: Identifiable, Hashable {
    let id: String
    let name: String
    let latitude: Double
    let longitude: Double
    let address: String?
    let city: String?
    /// State / county / län — what a traveler names when the town is too small to.
    let region: String?
    let country: String?
    let category: PlaceCategory
    /// The venue's own website, when Apple has one.
    var website: String? = nil
    /// A station or a car park: a real place, almost never what a post means.
    var isTransit = false
    /// Google's primaryType or Apple's category as a type id, when finer than `category` (`Subtypes`).
    var subtype: String? = nil
}

enum PlaceSearch {
    /// Worldwide point-of-interest search. No key, no quota, on Apple's servers.
    /// The places around a spot, closest first: "Where I am" in the save sheet (Sarp, 2026-10-26: "I'm
    /// at this place, how do I save it?"). Apple's points of interest, free; only kinds of place people go
    /// (web: `nearbyPlaces`, Google, the same 150 m).
    static func around(_ at: CLLocationCoordinate2D, meters: Double = 150, limit: Int = 6) async -> [PlaceCandidate] {
        let request = MKLocalPointsOfInterestRequest(center: at, radius: meters)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [
            .restaurant, .cafe, .bakery, .brewery, .winery, .nightlife, .foodMarket, .museum, .theater,
            .movieTheater, .musicVenue, .park, .nationalPark, .beach, .store, .spa, .landmark, .castle,
        ])
        let items = (try? await MKLocalSearch(request: request).start().mapItems) ?? []
        let here = CLLocation(latitude: at.latitude, longitude: at.longitude)
        return items.map(PlaceCandidate.init)
            .filter { isVenue($0) }
            .sorted { here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) < here.distance(from: CLLocation(latitude: $1.latitude, longitude: $1.longitude)) }
            .prefix(limit).map { $0 }
    }

    static func search(_ query: String, limit: Int = 5, near: CLLocationCoordinate2D? = nil) async throws -> [PlaceCandidate] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = .pointOfInterest
        // Around a Google Maps pin when there is one; otherwise the whole world
        // (without a region MapKit biases to the device's location).
        request.region = near.map { MKCoordinateRegion(center: $0, latitudinalMeters: 3000, longitudinalMeters: 3000) }
            ?? MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
                span: MKCoordinateSpan(latitudeDelta: 180, longitudeDelta: 360)
            )
        let response = try await MKLocalSearch(request: request).start()
        return response.mapItems.prefix(limit).map(PlaceCandidate.init)
    }
}

// MARK: - From a post to candidates

extension PlaceSearch {
    /// Turn an Instagram location tag into candidates. The tag alone often
    /// isn't enough ("Boreal" is tagged, MapKit knows "Restaurant Boreal"), so
    /// several cheap queries run together and merge, names containing the tag
    /// first: the tag as written; the account's display name when it overlaps
    /// the tag; tag + a category word from the caption; tag + a hashtag that
    /// names a city we already have.
    static func resolveTag(
        _ tag: String,
        ownerFullName: String?,
        ownerUsername: String? = nil,
        coauthors: [String] = [],
        caption: String?,
        hashtags: [String],
        cityHints: [String],
        extraQueries: [String] = []
    ) async -> [PlaceCandidate] {
        let tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let tagWords = words(tag)
        var queries: [String] = [tag]

        if let full = ownerFullName?.trimmingCharacters(in: .whitespacesAndNewlines),
           full.lowercased() != tag.lowercased(), overlaps(words(full), tagWords) {
            queries.append(full)
        }
        // The handle too: "restaurangvra" says restaurant when nothing else does.
        let text = "\(caption ?? "") \(hashtags.joined(separator: " ")) \(ownerFullName ?? "") \(ownerUsername ?? "")".lowercased()
        if let kind = categoryWords.first(where: { text.contains($0) }), !tag.lowercased().contains(kind) {
            queries.append("\(tag) \(kind)")
        }
        let hints = Set(cityHints.map { $0.lowercased().replacingOccurrences(of: " ", with: "") })
        if let city = hashtags.map({ $0.lowercased() }).first(where: { hints.contains($0) }) {
            queries.append("\(tag) \(city)")
        }
        // More queries to merge in (TikTok gives the tagged place's city).
        for q in extraQueries.map({ $0.trimmingCharacters(in: .whitespaces) }) where !q.isEmpty && !queries.contains(q) {
            queries.append(q)
        }

        // A city in a handle says where the tag is: "Criollo" from @criollo_oax, "JAJA" from @jaja.berlin (2026-10-16).
        let place = postCity(ownerUsername: ownerUsername, coauthors: coauthors, town: nil, hashtags: hashtags)
        if let place, !queries.contains("\(tag) \(place)") { queries.append("\(tag) \(place)") }

        let merged = await runAll(queries)
        func score(_ c: PlaceCandidate) -> Int {
            let n = c.name.lowercased()
            if n == tag.lowercased() { return 0 }
            if n.contains(tag.lowercased()) { return 1 }
            if overlaps(words(c.name), tagWords) { return 2 }
            return 3
        }
        // A result in a town named like the tag matched the town, not the venue ("VRÅ" → Vrå, Denmark).
        let venues = merged.filter { isVenue($0, asked: tag) && fold($0.city ?? "") != fold(tag) }.sorted { score($0) < score($1) }
        // Something in the handle's city: only those. Nothing there: a blog can tag a place elsewhere, keep all.
        guard let place, let near = await locate(place) else { return venues }
        let local = venues.filter { isNear($0, near) }
        return local.isEmpty ? venues : local
    }

    /// No location tag: the account that posted is the lead. A venue's own
    /// account is named like the venue — a blogger's is not, so these are
    /// suggestions to tap, never to auto-save.
    /// `town`: the post is tagged with a town, not a place — search the account there.
    /// `near`: the post is tagged with a street — search around it, drop what's far.
    static func resolveAccount(ownerFullName: String?, ownerUsername: String?, town: String? = nil, near: CLLocationCoordinate2D? = nil) async -> [PlaceCandidate] {
        var queries: [String] = []
        let ownerUsername = bareHandle(ownerUsername)
        if let full = ownerFullName.map(plain)?.trimmingCharacters(in: .whitespacesAndNewlines), full.count > 2 { queries.append(full) }
        if let handle = ownerUsername?.replacingOccurrences(of: "[._-]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces), handle.count > 2 { queries.append(handle) }
        let split = handleWithCity(ownerUsername)
        if let split { queries.append(split) }
        if let kindSplit = handleWithKind(ownerUsername) {
            queries.append(kindSplit)
            // The name alone too: Apple finds "Σεϋχέλλες" for "Seychelles Athens", nothing for "seychelles restaurant Athens".
            let bare = words(kindSplit).filter { !categoryWords.contains($0) }.joined(separator: " ")
            if bare.count >= 4 { queries.append(bare) }
        }
        if let town { queries += queries.filter { $0 != split }.map { "\($0) \(town)" } }
        guard !queries.isEmpty else { return [] }
        // A city glued to the handle pins the search there ("batasthlm": Bata the shoe shop in Spain is not it).
        let handleCity = cityOfHandle(ownerUsername)
        var near = near
        if near == nil, let handleCity { near = await locate(handleCity) }
        let merged = await runAll(queries, near: near)
        // Only places sharing a real word with the account: "jecca" must not suggest "JEC Arquitectura".
        // A handle glues the words together ("richterholtermann"): a long name word inside it counts too.
        // The handle's city is where, not who: "Stockholm University" doesn't match @batasthlm.
        let cityWords = words(handleCity ?? "")
        let nameWords = (words(ownerFullName ?? "") + words(ownerUsername ?? "") + words(split ?? "") + words(handleWithKind(ownerUsername) ?? ""))
            .filter { !cityWords.contains($0) && !categoryWords.contains($0) }
        let glued = (ownerUsername ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
        // The city glued to the handle ("batasthlm" → Stockholm) and a name exactly the account's rank first.
        // The handle without its city counts too: @elenamontreal is "Elena", not "Pizzéria Elena" (2026-10-16).
        let exact = Set([ownerFullName, ownerUsername, splitHandleCity(ownerUsername)?.name].compactMap { $0 }.map(letters))
        func rank(_ c: PlaceCandidate) -> Int {
            (handleCity != nil && fold(c.city ?? "") == fold(handleCity ?? "") ? 0 : 3)
                + (exact.contains(letters(c.name)) ? 0 : leadsWithHandle(c.name, ownerUsername) ? 1 : 2)
        }
        return merged.filter { c in
            isVenue(c) && isNear(c, near)
                && (overlaps(words(c.name), nameWords) || words(c.name).contains { $0.count >= 4 && glued.contains($0) }
                    || latinLike(c.name, nameWords))
        }
        .enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// The name's first words, glued, are a piece of the handle: "La Joya del Vino" for @lajoya_cantina_madrid
    /// ranks above "Joya Oriental", which only shares "joya" (2026-11-30). Two words at least: "Mantis Software"
    /// is not @mantisbcn's. Same rule as `leadsWithHandle` on the web.
    static func leadsWithHandle(_ name: String, _ username: String?) -> Bool {
        guard let username else { return false }
        let parts = Set((username.split { "._-".contains($0) }.map { letters(String($0)) }
            + [letters(username), letters(splitHandleCity(username)?.name ?? "")]).filter { $0.count >= 4 })
        let tokens = fold(name).split { !($0.isLetter || $0.isNumber) }.map(String.init)
        guard tokens.count >= 2 else { return false }
        return (2...min(4, tokens.count)).contains { parts.contains(tokens.prefix($0).joined()) }
    }

    /// A name in another script, spelled out in Latin, within one letter of a name word: Apple knows
    /// Seychelles in Athens only as "Σεϋχέλλες" → "seuchelles" (@seychellesrestaurant, 2026-10-19).
    static func latinLike(_ name: String, _ want: [String]) -> Bool {
        guard name.unicodeScalars.contains(where: { $0.value > 0x24F && CharacterSet.letters.contains($0) }),
              let latin = name.applyingTransform(.toLatin, reverse: false) else { return false }
        return words(latin).contains { w in w.count >= 6 && want.contains { $0.count == w.count && zip($0, w).filter { $0 != $1 }.count <= 1 } }
    }

    /// Named after one of the clues, not just in its city: Google asked "Luxury Listings" near Los Angeles
    /// answers UCLA and the Kia Forum (2026-10-17). A long word glued into a handle counts ("richterholtermann").
    static func namedLike(_ c: PlaceCandidate, _ clues: [String]) -> Bool {
        let name = nameWords(c.name, c)
        return clues.contains { clue in
            let want = nameWords(clue, c).filter { !categoryWords.contains($0) }
            return overlaps(name, want) || want.contains { w in w.count >= 8 && name.contains { $0.count >= 4 && w.contains($0) } }
        }
    }

    /// A post written in a Nordic language lifts places in its country: Liebling in Stockholm over the
    /// Liebling café in Vienna for a Swedish caption (Sarp, 2026-10-17). English says nothing (Copenhagen
    /// posts in English too). Common words only one language uses; two of them, and more than any other
    /// language, decide; a word in the handle counts twice; Danish-and-Norwegian words lift both. Apple's
    /// language detection missed a handle's "restaurang", so it's a word list, the same one in
    /// lib/language.ts. Change one, change the other.
    private static let nordicWords: [String: Set<String>] = [
        "sweden": ["och", "är", "inte", "från", "också", "eller", "välkommen", "välkomna", "öppet", "öppettider", "ikväll", "idag", "här", "kväll", "lördag", "söndag", "fredag", "måndag", "tisdag", "lördagar", "mån", "tis", "lör", "sön", "mycket", "hos", "boka", "gott", "även", "mellan", "alla", "dagar", "restaurang", "krog", "fika"],
        "denmark": ["åbent", "åben", "åbner", "hvad", "aften", "uge", "ugen", "køkken", "dejlig", "dejligt", "smørrebrød", "vores", "bestil"],
        "norway": ["åpent", "åpen", "åpner", "kveld", "ikveld", "etter", "uke", "uken", "hva", "kjøkken", "deilig", "deilige", "nå"],
        "dano": ["og", "ikke", "også", "velkommen", "fra", "lørdag", "søndag", "fredag", "mandag", "tirsdag", "frokost", "hyggelig", "spise", "forbi", "kun"],
        "finland": ["ja", "ei", "että", "tervetuloa", "auki", "ravintola", "kanssa", "myös", "tänään", "huomenna", "nähdään", "kiitos", "viikonloppuna", "ruoka", "olemme", "meillä", "kaikki"],
        "iceland": ["með", "við", "frá", "ekki", "velkomin", "opið", "kvöld", "matur", "veitingastaður"],
    ]
    private static let nordicCountry = ["sweden": "Sweden", "denmark": "Denmark", "norway": "Norway", "finland": "Finland", "iceland": "Iceland"]

    /// The countries a post's words point to: one, Denmark and Norway together, or none.
    static func languageCountries(caption: String?, username: String?) -> [String] {
        func split(_ s: String?) -> Set<String> {
            Set((s ?? "").lowercased().split { !$0.isLetter }.map(String.init))
        }
        let own = split(handleWithKind(username))
        let words = split(caption).union(own)
        func hits(_ k: String) -> Int { nordicWords[k]!.intersection(words).count + nordicWords[k]!.intersection(own).count }
        let named = nordicWords["dano"]!.union(nordicWords["denmark"]!).union(nordicWords["norway"]!)
        let dano = hits("dano") + words.filter { w in w.contains(where: { "æø".contains($0) }) && !named.contains(w) }.count
        let score = [
            "sweden": hits("sweden"), "denmark": hits("denmark") + dano, "norway": hits("norway") + dano, "finland": hits("finland"),
            "iceland": hits("iceland") + words.filter { w in w.contains(where: { "ðþ".contains($0) }) && !nordicWords["iceland"]!.contains(w) }.count,
        ]
        guard let best = score.values.max(), best >= 2 else { return [] }
        let top = Set(score.filter { $0.value == best }.keys)
        // Only Danish-and-Norwegian words: both. Any other tie says nothing.
        if top == ["denmark", "norway"] { return ["Denmark", "Norway"] }
        return top.count == 1 ? [nordicCountry[top.first!]!] : []
    }

    /// Places in those countries first, the order otherwise kept. A tie-break among suggestions, never a filter.
    static func lifted(_ cs: [PlaceCandidate], to countries: [String]) -> [PlaceCandidate] {
        guard !countries.isEmpty else { return cs }
        let here = { (c: PlaceCandidate) in countries.contains { fold($0) == fold(c.country ?? "") } }
        return cs.filter(here) + cs.filter { !here($0) }
    }

    /// Two names share a real word, accents aside.
    static func sharesWord(_ a: String, _ b: String) -> Bool { overlaps(words(a), words(b)) }

    private static func letters(_ s: String) -> String {
        fold(s).filter { $0.isLetter || $0.isNumber }
    }

    /// For comparing names: case, accents and maths letters away. "VRÅ" = "vra" (@restaurangvra), 𝐁𝐀𝐓𝐀 = bata.
    private static func fold(_ s: String) -> String {
        plain(s).precomposedStringWithCompatibilityMapping.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    // Small capitals have no plain form in Unicode's own mapping: "ᴍᴀɴᴛɪꜱ" (@mantisbcn, 2026-11-08) stayed unreadable.
    private static let smallCaps: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("ᴀʙᴄᴅᴇꜰɢʜɪᴊᴋʟᴍɴᴏᴘǫʀꜱᴛᴜᴠᴡʏᴢ", "abcdefghijklmnopqrstuvwyz"))
    /// A display name in small capitals as plain letters, to search with. Same rule as `plain` on the web.
    static func plain(_ s: String) -> String { String(s.map { smallCaps[$0] ?? $0 }) }

    /// A handle less the web address it ends in: "mariadelrio.es" → "mariadelrio". The ".es" kept María Del Río's
    /// handle from matching her name and hid that the account is the restaurant (2026-11-08). Same rule as `bareHandle` on the web.
    static func bareHandle(_ username: String?) -> String? {
        username?.replacingOccurrences(of: #"\.(com|net|org|es|cat|eus|gal|it|fr|de|at|ch|se|dk|no|fi|is|pt|nl|be|gr|eu|co|uk|co\.uk|bar|cafe|wine|restaurant)$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// The tag's own place: what Apple returns for a tag carries the tag's name and not much else. A lone result is
    /// saved without a tap only then: "Bar Sagarra" found only "Apa Del Col Nal Mixto José María De Sagarra De Bar"
    /// and would have saved it (2026-11-08). At most two words more than the tag ("Bar Restaurante La Janethe").
    /// Same rule as `namesTag` on the web.
    static func namesTag(_ c: PlaceCandidate, _ tag: String) -> Bool {
        if letters(c.name) == letters(tag) { return true }
        let t = Set(words(tag)), n = words(c.name)
        return n.contains { t.contains($0) && !categoryWords.contains($0) } && n.filter { !t.contains($0) }.count <= 2
    }

    /// "…Saturday 12:00-16:00 Vattugatan 13, Stockholm" → "Vattugatan 13, Stockholm"; "Cruza el río y llegas. Calle Doña
    /// Urraca 16." → "Calle Doña Urraca 16". Same rule as `addressIn` on the web.
    static func addressIn(_ text: String?) -> String? {
        guard let text else { return nil }
        let re = try! NSRegularExpression(pattern: #"(\p{L}[\p{L}'’.-]*(?:\s+\p{L}[\p{L}'’.-]*){0,3})\s+(\d{1,4}[a-zA-Z]?)(?:\s*,\s*(\p{L}[\p{L}'’ -]{1,30}\p{L}))?"#)
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r1 = Range(m.range(at: 1), in: text), let r2 = Range(m.range(at: 2), in: text) else { continue }
            let ws = text[r1].split(whereSeparator: \.isWhitespace).map(String.init)
            // Trailing words of the run first: "Saturday Vattugatan" → "Vattugatan".
            for i in ws.indices {
                let street = ws[i...].joined(separator: " ")
                if streetOfTag(street) != nil {
                    let town = Range(m.range(at: 3), in: text).map { String(text[$0]).trimmingCharacters(in: .whitespaces) }
                    return (["\(street) \(text[r2])"] + [town].compactMap { $0 }).joined(separator: ", ")
                }
            }
        }
        return nil
    }

    /// A profile is one venue: candidates named like the account, and of its kind when MapKit's
    /// category agrees ("Restaurant" ↔ Restaurant). Same rule as `profileMatches` on the web.
    static func profileMatches(_ cs: [PlaceCandidate], fullName: String?, username: String?, category: String?) -> [PlaceCandidate] {
        let names = words(fullName ?? "") + words(username ?? "")
        let glued = letters(username ?? "")
        let named = cs.filter { c in overlaps(words(c.name), names) || words(c.name).contains { $0.count >= 3 && glued.contains($0) } }
        let kind = (category ?? "").lowercased()
        let sameKind = named.filter { $0.category != .other && kind.contains($0.category.rawValue.lowercased()) }
        // The account names a kind we know and nothing is of it: Apple doesn't have the venue yet
        // (BATA, 2026-10-14). Better nothing than the Bata shoe shop.
        let knownKind = PlaceCategory.allCases.contains { $0 != .other && kind.contains($0.rawValue.lowercased()) }
        return knownKind ? sameKind : named
    }

    /// Untagged, or tagged with a street or a town: the venue is read off the post. Clues in
    /// order of trust: the caption's 📍 line, "at X in Y", a collab headline and its co-authors,
    /// then the posting account. All searched near the street when there is one; streets, towns
    /// and far-off namesakes dropped. `pinned`: the 📍 line answered, or the poster's own place
    /// (`isOwnPlace`), once and nobody else named — trusted like a tag.
    /// Same order as `resolveUntagged` in lib/google-places.ts.
    static func resolveUntagged(
        caption: String?, ownerFullName: String?, ownerUsername: String?, coauthors: [String],
        town: String?, near: CLLocationCoordinate2D?, hint: String? = nil, hashtags: [String] = []
    ) async -> (candidates: [PlaceCandidate], pinned: Bool, near: CLLocationCoordinate2D?) {
        // The post's city keeps every search there: without it "Thomas Straker" found Thomas Strake in Hanau
        // for a New York collab, and Apple's far-off junk kept Google from being asked (2026-10-16).
        // A hashtag counts too (#madridgastro), and else a street address in the caption ("Calle Doña Urraca 16"):
        // María Del Río's posts said Madrid only that way (2026-11-08).
        // A 📍 line that is only an address says where, not what: it places the post, and the place is the one the
        // post names ("📍Dirección: Carrer de Riudarenes, 7, …" + "📝 Restaurante: @contrabanbcn": Apple answered the
        // address with a police station, 2026-12-15).
        let pin = pinnedPlaceQuery(caption)
        let pinAddress = addressOnly(pin)
        var near = near
        let city = postCity(ownerUsername: ownerUsername, coauthors: coauthors, town: town, hashtags: hashtags)
        if near == nil {
            if let city { near = await locate(city) }
            else if let address = addressIn(caption) ?? pinAddress { near = await locate(address) }
        } else if let street = near, let city, let there = await locate(city),
                  CLLocation(latitude: there.latitude, longitude: there.longitude)
                    .distance(from: CLLocation(latitude: street.latitude, longitude: street.longitude)) > 30_000 {
            // A street tag found far from the city the post names is a namesake street: "Rue du Parc-Royal" was placed in a
            // Pyrenees village, and @causeriesparis's café on it in Paris was dropped as too far (2026-12-07). The city wins.
            near = there
        }
        func find(_ q: String?) async -> [PlaceCandidate] {
            guard let q else { return [] }
            return ((try? await search(q, limit: 6, near: near)) ?? []).filter { isVenue($0, asked: q) && isNear($0, near) }
        }
        let fromPin = pinAddress == nil ? await find(pin) : []
        if !fromPin.isEmpty { return (Array(fromPin.prefix(3)), true, near) }
        if let named = namedAddressQuery(caption) {
            let keys = words(named.name).filter { $0.count > 3 }
            let fromNamed = await find(named.query).filter { overlaps(words($0.name), keys.isEmpty ? words(named.name) : keys) }
            if !fromNamed.isEmpty { return (Array(fromNamed.prefix(3)), true, near) }
        }
        // "at Selma, …": a guess at a name, so the result has to carry it (not LittleBig in Bratislava).
        let atQuery = captionPlaceQuery(caption)
        let fromCaption = await find(atQuery).filter { overlaps(nameWords($0.name, $0), nameWords(atQuery ?? "", $0)) }
        var fromCollab: [PlaceCandidate] = []
        for name in collabNames(caption) {
            // A collab name is a guess at a venue: the result has to carry one of its words.
            fromCollab += (await find(name)).filter { overlaps(words($0.name), words(name)) }.prefix(2)
        }
        // Co-authors before the poster: on a collab the venue is rarely the one who posted.
        var fromAccounts: [PlaceCandidate] = []
        for handle in mentioned(coauthors, owner: ownerUsername) {
            fromAccounts += await resolveAccount(ownerFullName: nil, ownerUsername: handle, town: town, near: near).prefix(3)
        }
        let fromOwner = Array(await resolveAccount(ownerFullName: ownerFullName, ownerUsername: ownerUsername, town: town, near: near).prefix(3))
        // The poster found itself: a mentioned account's places far from it are a namesake. @lilliestuart
        // (a person) found "Stuart Studio" in Lille on Pophams' London post (2026-10-16).
        if let anchor = fromOwner.first(where: { namedLikeAccount($0, fullName: ownerFullName, username: ownerUsername) }) {
            let at = CLLocation(latitude: anchor.latitude, longitude: anchor.longitude)
            fromAccounts = fromAccounts.filter { CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(from: at) <= 100_000 }
        }
        // A venue posting about itself: its own place first, and saved by itself when it's the only one and the
        // post names nobody else (El Roca, Beak, Bon Jo, Bar la Janethe: all dug for or given up, 2026-11-01).
        let own = fromOwner.filter { isOwnPlace($0, fullName: ownerFullName, username: ownerUsername) }
        if own.count == 1, fromAccounts.isEmpty, fromCollab.isEmpty { return (own, true, near) }
        fromAccounts += fromOwner
        var seen = Set<String>()
        let merged = (own + Array(fromCaption.prefix(3)) + fromCollab + fromAccounts).filter { seen.insert($0.id).inserted }
        // On a collab, the venue carries the tag's or a collab name's words (VRÅ, not the Clarion Hotel it's in).
        // An account the post names (a co-author, an @mention) is the strongest lead: @arraval → Arraval first (2026-10-16).
        let handles = mentioned(coauthors, owner: ownerUsername)
            .flatMap { words(splitHandleCity($0)?.name ?? $0.replacingOccurrences(of: "[._-]+", with: " ", options: .regularExpression)) }
        let hints = (words(hint ?? "") + collabNames(caption).flatMap(words) + handles)
            .filter { !handleCityNames.contains($0) && !categoryWords.contains($0) }
        let ownIDs = Set(own.map(\.id))
        let ranked = merged.enumerated().sorted { a, b in
            let ha = ownIDs.contains(a.element.id) ? -1 : !hints.isEmpty && overlaps(words(a.element.name), hints) ? 0 : 1
            let hb = ownIDs.contains(b.element.id) ? -1 : !hints.isEmpty && overlaps(words(b.element.name), hints) ? 0 : 1
            return (ha, a.offset) < (hb, b.offset)
        }.map(\.element)
        return (Array(ranked.prefix(4)), false, near)
    }

    /// The poster's own place: named exactly like the account. "Garage Beer Co" for @garagebeerco, "Bon Jo" for
    /// @bonjo_paris (the handle less its city), "Beak" for BEAK (@beakbrewery). A display name alone isn't enough:
    /// a blogger called Estelle (@ellevousguide) is not the Estelle in Paris, so the handle has to hold the name too.
    /// Same rule as `isOwnPlace` in lib/google-places.ts.
    static func isOwnPlace(_ c: PlaceCandidate, fullName: String?, username: String?) -> Bool {
        let name = letters(c.name)
        guard name.count >= 4, let username = bareHandle(username) else { return false }
        let core = splitHandleCity(username)?.name ?? username
        let bare = words(handleWithKind(core) ?? "").filter { !categoryWords.contains($0) }.joined(separator: " ")
        // "Lo Gat" for @gatbxl: an article in front of the name isn't part of the account's (2026-11-17).
        let unarticled = letters(c.name.replacingOccurrences(of: article, with: "", options: [.regularExpression, .caseInsensitive]))
        if [username, core, bare].map(letters).contains(where: { $0 == name || (unarticled.count >= 3 && $0 == unarticled) }) { return true }
        guard let fullName else { return false }
        return letters(fullName) == name && letters(username).contains(name)
    }
    private static let article = #"^(?:(?:the|le|la|les|lo|il|el|los|las|der|die|das|het|de|den)\s+|l['’]\s*)"#

    /// A place named after the account, own or not: "Pophams Bakery" for @pophams. "95 Auto Service" for SERVICE95,
    /// a magazine, is not: it anchored the search and threw Stamba Hotel (a co-author in Tbilisi) out as too far (2026-11-17).
    /// Same rule as `namedLikeAccount` on the web.
    static func namedLikeAccount(_ c: PlaceCandidate, fullName: String?, username: String?) -> Bool {
        if isOwnPlace(c, fullName: fullName, username: username) { return true }
        let u = bareHandle(username)
        let core = letters(splitHandleCity(u)?.name ?? u ?? "")
        return core.count >= 4 && letters(c.name).contains(core)
    }

    // Accounts that write about places, not places: their @mention leads nowhere ("The Timeout" for @timeoutparis
    // on a Specimen Burger reel, 2026-11-01).
    private static let media = ["timeout", "michelin", "infatuation", "cntraveler", "condenast", "worlds50best", "monocle"]

    /// The accounts a post names besides the poster, media dropped, and the ones with a kind glued on
    /// ("specimenburger") first: they are venues more surely than a person's handle. Same rule as `mentioned` on the web.
    static func mentioned(_ coauthors: [String], owner: String?) -> [String] {
        let kept = coauthors.filter { u in u != owner && !media.contains { letters(u).contains($0) } }
        return kept.filter { handleWithKind($0) != nil } + kept.filter { handleWithKind($0) == nil }
    }

    /// Somewhere to go: not a station or a car park unless its name was asked for ("vR" offered
    /// Stockholm Central), and not a town named like itself ("Vrå"). Same rule as `isVenue` on the web.
    static func isVenue(_ c: PlaceCandidate, asked: String? = nil) -> Bool {
        // Searched "VRÅ", got Vrå the Danish town, its station and its school: a result in a town named like the search.
        if let asked, let city = c.city, fold(city) == fold(asked.trimmingCharacters(in: .whitespaces)) { return false }
        // The name has to be asked for, not the city it's in: "Barcelona-El Prat Airport" for an account in Barcelona (Arraval, 2026-10-16).
        if c.isTransit || transitName.firstMatch(in: c.name, range: NSRange(c.name.startIndex..., in: c.name)) != nil {
            return asked.map { overlaps(nameWords(c.name, c), nameWords($0, c)) } ?? false
        }
        // A town or a street: named like its town ("Vrå"), or like a street ("Vattugatan").
        if c.category == .other, c.name.lowercased() == c.city?.lowercased() || streetOfTag(c.name) != nil { return false }
        return true
    }

    // Transport that comes back untyped, known by its name ("Ferry de Barcelona"). Same list in lib/google-places.ts.
    private static let transitName = try! NSRegularExpression(
        pattern: #"(^|[^\p{L}])(airport|aeropuerto|aeroport|aéroport|aeroporto|flughafen|lufthavn|flygplats|lentoasema|havalimanı|ferry|ferries|ferri|terminal|estación|estació|gare|bahnhof|station)([^\p{L}]|$)"#,
        options: .caseInsensitive
    )

    /// A name's words that say who, not where: no city a handle can name, nor the result's own town or region.
    private static func nameWords(_ s: String, _ c: PlaceCandidate? = nil) -> [String] {
        let whereWords = Set(words(c?.city ?? "") + words(c?.region ?? ""))
        return words(s).filter { !handleCityNames.contains($0) && !whereWords.contains($0) }
    }

    /// Where a post is, when it says: a city in a co-author's or the poster's handle ("strakers_nyc",
    /// "selma__paris"), else a town tag, else a hashtag naming a city (#tokyo: 楽園 is in Tokyo, not Fukuoka).
    /// Same rule as `postCity` in lib/google-places.ts.
    static func postCity(ownerUsername: String?, coauthors: [String], town: String?, hashtags: [String] = []) -> String? {
        for u in coauthors + [ownerUsername].compactMap({ $0 }) { if let city = cityOfHandle(u) { return city } }
        if let town { return town }
        // #tokyo, or a city at the start of a longer tag: #BerlinGuide, #BerlinSpots (gatrooms, 2026-10-16).
        for h in hashtags {
            let key = fold(h).filter { ("a"..."z").contains($0) }
            if let city = handleCitiesGlued.first(where: { $0.0 == key })?.1
                ?? handleCitiesGlued.first(where: { $0.0.count >= 5 && key.hasPrefix($0.0) })?.1 { return city }
        }
        return nil
    }

    /// Within 30 km of a street tag's pin, or anywhere without one ("Bata, Ragusa" for a Stockholm post).
    static func isNear(_ c: PlaceCandidate, _ near: CLLocationCoordinate2D?) -> Bool {
        guard let near else { return true }
        return CLLocation(latitude: c.latitude, longitude: c.longitude)
            .distance(from: CLLocation(latitude: near.latitude, longitude: near.longitude)) <= 30_000
    }

    /// Where a street tag is: MapKit's address search, then the street alone
    /// (Apple doesn't know "Hornsgatan, Södermalm", only "Hornsgatan").
    static func locate(_ query: String) async -> CLLocationCoordinate2D? {
        for q in [query, streetOfTag(query)].compactMap({ $0 }) {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = q
            request.resultTypes = .address
            if let pin = try? await MKLocalSearch(request: request).start().mapItems.first?.placemark.coordinate { return pin }
        }
        return nil
    }

    /// A location tag that names a street, not a place: "Vattugatan", "Hornsgatan, Södermalm",
    /// "Carrer de Girona 145". It says where to look, never what (Mert, 2026-10-14).
    /// Same rule as `streetOfTag` in lib/google-places.ts.
    static func streetOfTag(_ tag: String?) -> String? {
        guard let first = tag?.split(separator: ",").first?.trimmingCharacters(in: .whitespaces), !first.isEmpty else { return nil }
        let ws = first.lowercased().split(separator: " ").map(String.init)
        let last = ws.last.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 } ?? ""
        if ws.contains(where: { w in streetEndings.contains { w.count > $0.count + 2 && w.hasSuffix($0) } }) { return first }
        if ws.count > 1, streetWords.contains(last) { return first }
        if ws.count > 1, streetPrefixes.contains(ws[0]) { return first }
        if ws.count > 2, streetPrefixesJoined.contains(ws[0]),
           ws[1].range(of: #"^(de|du|des|del|della|dei|degli|delle|di|d['’].*)$"#, options: .regularExpression) != nil { return first }
        return nil
    }
    private static let streetEndings = ["gatan", "vägen", "gränd", "gade", "straße", "strasse", "straat", "gasse", "caddesi", "sokak", "sokağı"]
    private static let streetWords = ["street", "st", "road", "rd", "avenue", "ave", "boulevard", "blvd", "lane", "caddesi", "sokak", "sokağı", "cd", "sk"]
    private static let streetPrefixes = ["carrer", "calle", "avenida", "avinguda", "rua", "passeig", "paseo"]
    // French and Italian ones only with the "de / du / della" that joins the name: "Rue du Parc-Royal" (Causeries,
    // 2026-11-01) is a street, "Rue Blanche" may be a bar.
    private static let streetPrefixesJoined = ["rue", "avenue", "boulevard", "bd", "quai", "place", "allée", "impasse", "chemin", "via", "viale", "piazza", "piazzale", "corso", "largo", "vicolo"]

    /// A caption line that names the place and gives its address: "The Blue Moon, 55 Rue de la Roquette, 75011 Paris"
    /// (a reel tagged only with the street, 2026-11-11). Said as plainly as a 📍 line, so trusted like one; the result
    /// has to carry the name's words, or the address itself would answer. Same rule as `namedAddressQuery` on the web.
    static func namedAddressQuery(_ caption: String?) -> (name: String, query: String)? {
        for line in (caption ?? "").components(separatedBy: "\n") {
            let parts = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard parts.count >= 2 else { continue }
            let name = parts[0], address = parts[1]
            guard name.split(whereSeparator: \.isWhitespace).count <= 5,
                  name.range(of: #"^[\p{Lu}\d]"#, options: .regularExpression) != nil,
                  !name.contains("#"), !name.contains("@"), streetOfTag(name) == nil else { continue }
            // A house number, before the street ("55 Rue de la Roquette") or after it ("Carrer de Girona 145").
            guard address.rangeOfCharacter(from: .decimalDigits) != nil else { continue }
            let street = address
                .replacingOccurrences(of: #"^\d{1,4}[a-zA-Z]?\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s+\d{1,4}[a-zA-Z]?$"#, with: "", options: .regularExpression)
            guard streetOfTag(street) != nil else { continue }
            return (name, String(parts.joined(separator: ", ").prefix(120)))
        }
        return nil
    }

    /// The caption's "📍 Prodigi" line, plus the address on the line below it.
    /// Same rule as `pinnedPlaceQuery` in lib/google-places.ts.
    static func pinnedPlaceQuery(_ caption: String?) -> String? {
        let lines = (caption ?? "").components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let lead = try! NSRegularExpression(pattern: #"^(?:📍|📌|(?:location|address|adress|adresse|dirección)(?:\s+of\s+the\s+\p{L}+)?\s*:)\x{FE0F}?"#, options: .caseInsensitive)
        func leads(_ l: String) -> Bool { lead.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)) != nil }
        func clean(_ l: String) -> String {
            // "📍@gatbxl Rue Lesbroussart 67": the account stands for the venue's name, its city split off ("gat") (2026-11-17).
            var s = lead.stringByReplacingMatches(in: l, range: NSRange(l.startIndex..., in: l), withTemplate: "")
            let at = try! NSRegularExpression(pattern: #"@([\p{L}\d._]+)"#)
            for m in at.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
                guard let whole = Range(m.range, in: s), let h = Range(m.range(at: 1), in: s) else { continue }
                let handle = String(s[h])
                let name = splitHandleCity(handle)?.name ?? handle.replacingOccurrences(of: "[._]+", with: " ", options: .regularExpression)
                s.replaceSubrange(whole, with: " \(name) ")
            }
            return s
                .replacingOccurrences(of: "[@#]", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        // "📌 Save it for your next walk" asks something of the reader; it names no place (amsterdamworld, 2026-11-01).
        let asks = try! NSRegularExpression(pattern: #"^(save|follow|tag|share|send|comment|like|turn on|dm|book|link in)\b"#, options: .caseInsensitive)
        func asksReader(_ l: String) -> Bool { let c = clean(l); return asks.firstMatch(in: c, range: NSRange(c.startIndex..., in: c)) != nil }
        guard let i = lines.firstIndex(where: { leads($0) && !asksReader($0) }) else { return nil }
        var q = clean(lines[i])
        let below = i + 1 < lines.count ? lines[i + 1] : ""
        let next = clean(below)
        // The address on the line below: has a number or a comma, and isn't hashtags.
        if !next.isEmpty, !below.hasPrefix("#"), !leads(below),
           next.rangeOfCharacter(from: .decimalDigits) != nil || next.contains(",") || q.count < 3 {
            q = "\(q) \(next)".trimmingCharacters(in: .whitespaces)
        }
        return q.count >= 3 ? String(q.prefix(120)) : nil
    }

    /// A 📍 line's text when it is only an address: a street first (after a "Dirección:" label), with a house number.
    /// "Carrer de Riudarenes, 7, Ciutat Vella, 08002 Barcelona" is; "gat Rue Lesbroussart 67" names the place first.
    /// Same rule as `addressOnly` in lib/google-places.ts.
    static func addressOnly(_ line: String?) -> String? {
        guard let line else { return nil }
        let rest = line.replacingOccurrences(of: #"^(?:dirección|direccion|address|adress|adresse|adreça|indirizzo)\s*:\s*"#,
                                             with: "", options: [.regularExpression, .caseInsensitive])
        guard streetOfTag(rest) != nil, rest.rangeOfCharacter(from: .decimalDigits) != nil else { return nil }
        return rest
    }

    /// A collab headline: "BROTH BOY x VRÅ" → both names, the capitalised words touching the x.
    /// Same rule as `collabNames` in lib/google-places.ts.
    static func collabNames(_ caption: String?) -> [String] {
        let first = (caption ?? "").components(separatedBy: "\n").first ?? ""
        let cleaned = first.replacingOccurrences(of: #"[^\p{L}\p{N}\s×&'’.-]"#, with: " ", options: .regularExpression)
        let parts = cleaned.components(separatedBy: try! NSRegularExpression(pattern: #"\s+[x×]\s+"#, options: .caseInsensitive))
        guard parts.count == 2 else { return [] }
        func name(_ ws: [String]) -> [String] {
            var run: [String] = []
            for w in ws { guard w.first?.isUppercase == true, run.count < 3 else { break }; run.append(w) }
            return run
        }
        let split: (String) -> [String] = { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        let left = name(split(parts[0]).reversed()).reversed().joined(separator: " ")
        let right = name(split(parts[1])).joined(separator: " ")
        return [left, right].filter { $0.count >= 3 }
    }

    private static let areaNames: Set<String> = Set(Metros.areas.map { fold($0.name) })

    private static let regionNames: Set<String> = {
        var names: Set<String> = ["usa", "uk", "uae", "england", "scotland", "italia", "españa", "deutschland", "sverige", "danmark", "türkiye"]
        // Instagram tags US, Canadian and Australian towns "Los Angeles, California" (luxury_listings, 2026-10-17).
        names.formUnion(["alabama", "alaska", "arizona", "arkansas", "california", "colorado", "connecticut", "delaware", "florida", "georgia", "hawaii", "idaho", "illinois", "indiana", "iowa", "kansas", "kentucky", "louisiana", "maine", "maryland", "massachusetts", "michigan", "minnesota", "mississippi", "missouri", "montana", "nebraska", "nevada", "new hampshire", "new jersey", "new mexico", "new york", "north carolina", "north dakota", "ohio", "oklahoma", "oregon", "pennsylvania", "rhode island", "south carolina", "south dakota", "tennessee", "texas", "utah", "vermont", "virginia", "washington", "west virginia", "wisconsin", "wyoming", "district of columbia", "ontario", "quebec", "québec", "british columbia", "alberta", "nova scotia", "new south wales", "victoria", "queensland", "western australia", "south australia", "tasmania"])
        let en = Locale(identifier: "en")
        for region in Locale.Region.isoRegions {
            if let name = en.localizedString(forRegionCode: region.identifier) { names.insert(name.lowercased()) }
        }
        return names
    }()

    /// A location tag that names a town, not a place: "Ostuni, Puglia, Italy", "Paris, France".
    /// Three or more parts, two ending in a country or a travel area ("Begur, Costa Brava": Bar la Janethe,
    /// 2026-11-01), or a known city alone ("Athens": Seychelles, not the islands, 2026-10-19). Returns the town; nil for a place tag
    /// ("Septime, Paris" keeps its name). Same rule as `areaOfTag` in lib/google-places.ts.
    static func areaOfTag(_ tag: String?) -> String? {
        let parts = (tag ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.count >= 3 || (parts.count == 2 && (regionNames.contains(parts[1].lowercased()) || areaNames.contains(fold(parts[1])))) { return parts[0] }
        if parts.count == 1, knownCities.contains(fold(parts[0])) { return parts[0] }
        // A neighbourhood: "Barri de Sants" found Sants station and another tavern for Bitxo Taverna (2026-11-08).
        if let first = parts.first, first.range(of: #"^(barri|barrio|bairro|quartier|quartiere|rione|kiez|distrito|districte)\s+\p{L}"#, options: [.regularExpression, .caseInsensitive]) != nil { return first }
        return nil
    }

    // Cities restaurants put in their handle: "barabbacph", "joe_nyc", "cafe.sthlm", "criollo_oax".
    // The cities a Monocle reader travels to (Sarp, 2026-10-16). Same lists in lib/google-places.ts.
    // Glued: also found stuck to the end of the name ("barabbacph"): full names and codes that end no ordinary word.
    private static let handleCitiesGlued: [(String, String)] = [
        ("oslo", "Oslo"), ("osl", "Oslo"), ("copenhagen", "Copenhagen"), ("cph", "Copenhagen"), ("kbh", "Copenhagen"), ("kobenhavn", "Copenhagen"),
        ("stockholm", "Stockholm"), ("sthlm", "Stockholm"), ("gothenburg", "Gothenburg"), ("goteborg", "Gothenburg"), ("gbg", "Gothenburg"), ("malmo", "Malmö"),
        ("helsinki", "Helsinki"), ("hki", "Helsinki"), ("reykjavik", "Reykjavík"), ("london", "London"), ("ldn", "London"), ("dublin", "Dublin"),
        ("edinburgh", "Edinburgh"), ("paris", "Paris"), ("lyon", "Lyon"), ("marseille", "Marseille"), ("bordeaux", "Bordeaux"), ("amsterdam", "Amsterdam"),
        ("brussels", "Brussels"), ("bruxelles", "Brussels"), ("antwerp", "Antwerp"), ("berlin", "Berlin"), ("hamburg", "Hamburg"), ("munich", "Munich"),
        ("munchen", "Munich"), ("vienna", "Vienna"), ("wien", "Vienna"), ("zurich", "Zürich"), ("zuerich", "Zürich"), ("geneva", "Geneva"),
        ("prague", "Prague"), ("praha", "Prague"), ("budapest", "Budapest"), ("copenhague", "Copenhagen"), ("bxl", "Brussels"), ("warsaw", "Warsaw"), ("krakow", "Kraków"),
        ("barcelona", "Barcelona"), ("bcn", "Barcelona"), ("madrid", "Madrid"), ("sevilla", "Seville"), ("seville", "Seville"), ("valencia", "Valencia"),
        ("donostia", "San Sebastián"), ("sansebastian", "San Sebastián"), ("mallorca", "Mallorca"), ("ibiza", "Ibiza"), ("lisbon", "Lisbon"), ("lisboa", "Lisbon"),
        ("porto", "Porto"), ("milano", "Milan"), ("milan", "Milan"), ("roma", "Rome"), ("rome", "Rome"), ("napoli", "Naples"),
        ("firenze", "Florence"), ("florence", "Florence"), ("venezia", "Venice"), ("venice", "Venice"), ("torino", "Turin"), ("bologna", "Bologna"),
        ("athens", "Athens"), ("athina", "Athens"), ("istanbul", "Istanbul"), ("tbilisi", "Tbilisi"), ("beirut", "Beirut"), ("telaviv", "Tel Aviv"),
        ("marrakech", "Marrakech"), ("marrakesh", "Marrakech"), ("capetown", "Cape Town"), ("dubai", "Dubai"), ("tokyo", "Tokyo"), ("kyoto", "Kyoto"),
        ("osaka", "Osaka"), ("seoul", "Seoul"), ("taipei", "Taipei"), ("hongkong", "Hong Kong"), ("singapore", "Singapore"), ("bangkok", "Bangkok"),
        ("bkk", "Bangkok"), ("melbourne", "Melbourne"), ("sydney", "Sydney"), ("nyc", "New York"), ("newyork", "New York"), ("newyorkcity", "New York"), ("brooklyn", "Brooklyn"), ("losangeles", "Los Angeles"),
        ("sanfrancisco", "San Francisco"), ("chicago", "Chicago"), ("miami", "Miami"), ("portland", "Portland"), ("toronto", "Toronto"), ("montreal", "Montréal"),
        ("vancouver", "Vancouver"), ("cdmx", "Mexico City"), ("mexicocity", "Mexico City"), ("neworleans", "New Orleans"), ("austin", "Austin"), ("oaxaca", "Oaxaca"), ("oax", "Oaxaca"), ("buenosaires", "Buenos Aires"), ("saopaulo", "São Paulo"),
        ("lima", "Lima"), ("bogota", "Bogotá"), ("medellin", "Medellín"), ("havana", "Havana"),
    ]
    // Last: short codes, counted only as the handle's last part of their own ("cafe_lx", not "felix").
    private static let handleCitiesLast: [String: String] = Dictionary(uniqueKeysWithValues: [
        ("lx", "Lisbon"), ("lis", "Lisbon"), ("par", "Paris"), ("ber", "Berlin"), ("ams", "Amsterdam"), ("mil", "Milan"),
        ("mi", "Milan"), ("rom", "Rome"), ("ath", "Athens"), ("ist", "Istanbul"), ("tyo", "Tokyo"), ("zrh", "Zürich"),
        ("vie", "Vienna"), ("muc", "Munich"), ("prg", "Prague"), ("edi", "Edinburgh"), ("dub", "Dublin"),
        ("tlv", "Tel Aviv"), ("hk", "Hong Kong"), ("sg", "Singapore"), ("syd", "Sydney"), ("mel", "Melbourne"), ("la", "Los Angeles"), ("ny", "New York"),
        ("nola", "New Orleans"), ("sf", "San Francisco"), ("mtl", "Montréal"), ("atx", "Austin"), ("bsas", "Buenos Aires"), ("cpt", "Cape Town"),
    ])
    /// "Tokyo", "BERLIN": a line that is only a city's name names no place (a slide's cover, gatrooms 2026-10-16).
    static func isCityName(_ s: String) -> Bool {
        let key = fold(s).filter { $0.isLetter }
        return handleCitiesGlued.contains { $0.0 == key || fold($0.1).filter(\.isLetter) == key }
    }

    /// Every city a handle can name, for telling a city word from a name word.
    /// The handle lists' cities by full name, for a tag that is only a city ("Athens").
    private static let knownCities: Set<String> = Set((handleCitiesGlued.map(\.1) + handleCitiesLast.values).map { fold($0) })
    private static let handleCityNames: Set<String> = Set((handleCitiesGlued.map(\.1) + handleCitiesLast.values).flatMap { fold($0).split(separator: " ").map(String.init) })

    /// "restaurangvra" → "restaurang vra": a category word glued on. Same rule as `handleWithKind` on the web.
    static func handleWithKind(_ username: String?) -> String? {
        let h = (bareHandle(username) ?? "").lowercased().filter { !"._-".contains($0) }
        for w in categoryWords.filter({ $0.allSatisfy { ("a"..."z").contains($0) } }).sorted(by: { $0.count > $1.count }) {
            if h.count >= w.count + 3, h.hasPrefix(w) { return "\(w) \(h.dropFirst(w.count))" }
            if h.count >= w.count + 3, h.hasSuffix(w) { return "\(h.dropLast(w.count)) \(w)" }
        }
        return nil
    }

    /// "barabbacph" → "barabba Copenhagen"; nil when the handle carries no city.
    static func handleWithCity(_ username: String?) -> String? {
        splitHandleCity(username).map { [$0.name, $0.city].filter { !$0.isEmpty }.joined(separator: " ") }
    }

    /// "strakers_nyc" → "New York"; nil when the handle carries no city.
    static func cityOfHandle(_ username: String?) -> String? { splitHandleCity(username)?.city }

    private static func splitHandleCity(_ username: String?) -> (name: String, city: String)? {
        let parts = (bareHandle(username) ?? "").lowercased().split { "._-".contains($0) }.map(String.init)
        if parts.count > 1, let city = handleCitiesLast[parts[parts.count - 1]] { return (parts.dropLast().joined(separator: " "), city) }
        for i in stride(from: parts.count - 1, through: 0, by: -1) {
            let p = parts[i]
            if i > 0, let city = handleCitiesGlued.first(where: { $0.0 == p })?.1 {
                return ((Array(parts[..<i]) + Array(parts[(i + 1)...])).joined(separator: " "), city)
            }
            for (code, city) in handleCitiesGlued where p.count >= code.count + 3 && p.hasSuffix(code) {
                return ((Array(parts[..<i]) + [String(p.dropLast(code.count))] + Array(parts[(i + 1)...])).joined(separator: " "), city)
            }
        }
        return nil
    }

    /// A Google Maps link names one place: search its name around its pin, nearest first.
    static func resolveLink(name: String, near: CLLocationCoordinate2D?) async -> [PlaceCandidate] {
        let found = (try? await search(name, limit: 5, near: near)) ?? []
        guard let near else { return found }
        let here = CLLocation(latitude: near.latitude, longitude: near.longitude)
        let sorted = found.sorted {
            CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(from: here)
                < CLLocation(latitude: $1.latitude, longitude: $1.longitude).distance(from: here)
        }
        // The nearest sits right on the pin (≈100 m): that's the place, no need to ask.
        if let first = sorted.first, CLLocation(latitude: first.latitude, longitude: first.longitude).distance(from: here) < 120 {
            return [first]
        }
        return Array(sorted.prefix(3))
    }

    /// Port of the web's `captionPlaceQuery`: "dinner at Cal Pep in Barcelona"
    /// → "Cal Pep Barcelona"; also after "check out / head to / visit / stop by" ("check out Bisou.", 2026-11-01),
    /// never across a line break. Pattern matching only; suggestions, never auto-saved.
    static func captionPlaceQuery(_ caption: String?) -> String? {
        guard let caption else { return nil }
        // A full stop ends the name ("check out Bisou. Each drink…"); one inside a word stays.
        let cap = #"[\p{Lu}\d](?:[\p{L}\d'’&-]|\.(?=[\p{L}\d]))*"#
        let pattern = #"(?:^|\s)(?:at|@|en|à|på|bei|[Cc]heck out|[Hh]ead to|[Vv]isit|[Ss]top by)[ \t]+("# + cap + #"(?:[ \t]+(?:de|del|la|le|du|of|the|&|"# + cap + #"))*)(?:[ \t]+in[ \t]+("# + cap + #"(?:[ \t]+"# + cap + #")*))?"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: caption, range: NSRange(caption.startIndex..., in: caption)),
              let placeRange = Range(m.range(at: 1), in: caption) else { return nil }
        let trim: (Substring) -> String = { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,! ")) }
        let place = trim(caption[placeRange])
        guard place.count >= 3, !["the", "my", "our", "this"].contains(place.lowercased()) else { return nil }
        if let cityRange = Range(m.range(at: 2), in: caption) { return "\(place) \(trim(caption[cityRange]))" }
        return place
    }

    /// All queries in parallel, merged in order, de-duplicated by id.
    private static func runAll(_ queries: [String], near: CLLocationCoordinate2D? = nil) async -> [PlaceCandidate] {
        let unique = Array(NSOrderedSet(array: queries)) as? [String] ?? queries
        let results: [[PlaceCandidate]] = await withTaskGroup(of: (Int, [PlaceCandidate]).self) { group in
            for (i, q) in unique.enumerated() {
                group.addTask { (i, (try? await search(q, limit: 6, near: near)) ?? []) }
            }
            var out = Array(repeating: [PlaceCandidate](), count: unique.count)
            for await (i, list) in group { out[i] = list }
            return out
        }
        var seen = Set<String>(), merged: [PlaceCandidate] = []
        for c in results.flatMap({ $0 }) where seen.insert(c.id).inserted { merged.append(c) }
        return merged
    }

    private static let categoryWords = [
        "restaurant", "ristorante", "restaurang", "bistro", "brasserie", "trattoria", "osteria", "taverna",
        "bar", "cocktail", "wine bar", "vinbar", "pub",
        "cafe", "café", "coffee", "kaffe", "kahvila",
        "bakery", "bageri", "boulangerie", "pastry", "konditori",
        "hotel", "hostel", "guesthouse", "b&b",
        "vineyard", "vingård", "winery",
        "museum", "gallery", "galleri",
        "shop", "store", "boutique", "butik",
        "beach", "park", "spa",
    ]

    private static func words(_ s: String) -> [String] {
        fold(s).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 }
    }
    private static func overlaps(_ a: [String], _ b: [String]) -> Bool { a.contains { b.contains($0) } }

    /// The same name, case, accents and punctuation aside: a tag "Eemnes" and Apple's spot "Eemnes".
    static func sameName(_ a: String, _ b: String) -> Bool { words(a) == words(b) }
}

extension PlaceCandidate {
    init(_ item: MKMapItem) {
        let placemark = item.placemark
        let coordinate = placemark.coordinate
        let name = item.name ?? "Unnamed place"
        self.init(
            id: "\(name)|\(coordinate.latitude),\(coordinate.longitude)",
            name: name,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            address: placemark.title,
            city: placemark.locality ?? placemark.subAdministrativeArea ?? placemark.administrativeArea,
            region: placemark.administrativeArea,
            // English from the ISO code: MapKit gives the local name ("日本"), and the
            // country chips and the web say "Japan".
            country: placemark.isoCountryCode.flatMap { Locale(identifier: "en").localizedString(forRegionCode: $0) } ?? placemark.country,
            category: PlaceCategory.from(item.pointOfInterestCategory, name: name),
            website: item.url?.absoluteString,
            isTransit: [.publicTransport, .parking, .gasStation, .evCharger].contains(item.pointOfInterestCategory),
            subtype: Subtypes.fromApple(item.pointOfInterestCategory)
        )
    }
}

private extension String {
    func components(separatedBy re: NSRegularExpression) -> [String] {
        var out: [String] = [], start = startIndex
        for m in re.matches(in: self, range: NSRange(startIndex..., in: self)) {
            guard let r = Range(m.range, in: self) else { continue }
            out.append(String(self[start..<r.lowerBound])); start = r.upperBound
        }
        out.append(String(self[start...]))
        return out
    }
}

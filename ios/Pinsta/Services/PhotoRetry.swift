import Foundation
import SwiftData

/// A place never goes without a photo. Normally the post's image is saved with
/// the pin; if the post couldn't be read at that moment (Apify busy, network),
/// this tries again on launch and foreground. Every try is a paid read on the
/// server, so failures back off, the least-tried go first (one bad post can't
/// starve the rest), and a deleted or private post is given up on for good.
/// Places imported from a list all go in one pass, not five per open: a big import
/// used to fill in over many opens of the app.
enum PhotoRetry {
    private static var running = false
    /// Asked again while a pass ran (an import saving place after place): one more pass after it.
    private static var again = false

    @MainActor
    static func run(in context: ModelContext) async {
        guard !running else { again = true; return }
        running = true
        defer { running = false }
        repeat {
            again = false
            await pass(in: context)
        } while again && !Task.isCancelled
    }

    @MainActor
    private static func pass(in context: ModelContext) async {
        let d = FetchDescriptor<Place>(predicate: #Predicate { $0.imageData == nil && !$0.photoGaveUp })
        let now = Date.now
        // A place with no post (a typed name, a check-in, a Maps link, a list import) has a Maps link
        // instead: it asks Google for a photo by name and pin (/api/photo). Before 2026-12-19 only list
        // imports did, and a typed name stayed without a photo (Sarp: "it doesn't save the thumbnail").
        let due = ((try? context.fetch(d)) ?? [])
            .filter { ($0.photoNextTry ?? .distantPast) <= now }
            .sorted { $0.photoAttempts < $1.photoAttempts }
        let noPost = { (p: Place) in SourceURL.parse(p.instagramURL)?.kind == .google }
        // Posts: five per pass (each is a paid read). Places without a post: all of them.
        let batch = due.filter { !noPost($0) }.prefix(5) + due.filter(noPost)
        for place in batch {
            let id = place.id, url = place.instagramURL
            var data: Data?
            var gone = false
            do {
                if SourceURL.parse(url)?.kind == .google {
                    switch try await PhotoLookup.near(name: place.name, latitude: place.latitude, longitude: place.longitude) {
                    case .some(let imageURL): data = await ImageLoader.data(from: imageURL)
                    case .none: gone = true  // Google has no photo of it
                    }
                } else {
                    let post = try await PostReader.read(url)
                    data = await ImageLoader.data(from: post.imageURL)
                }
            } catch let error as PostReader.APIError {
                gone = error.permanent
            } catch {}
            // A cancelled pass (the view went away) isn't the post's fault.
            guard !Task.isCancelled else { return }
            guard let place = Place.find(id, in: context) else { continue }
            if let data {
                place.imageData = data
            } else if gone {
                place.photoGaveUp = true
            } else {
                place.photoAttempts += 1
                place.photoNextTry = Backoff.next(after: place.photoAttempts)
                if place.photoAttempts >= Backoff.limit { place.photoGaveUp = true }
            }
            try? context.save()
        }
    }
}

/// When a failed background lookup may run again: 6 h, 12 h, 1 day … capped at
/// two weeks, and `limit` failures in a row means stop asking.
enum Backoff {
    static let limit = 6

    static func next(after attempts: Int, from now: Date = .now) -> Date {
        let hours = min(6 * pow(2, Double(max(attempts - 1, 0))), 14 * 24)
        return now.addingTimeInterval(hours * 3600)
    }
}

/// Google's photo of a place known by name and pin (`/api/photo`): for places imported
/// from a list, which have no post. nil = Google has none; throws when the call failed.
enum PhotoLookup {
    private struct Answer: Decodable { let imageUrl: String? }

    static func near(name: String, latitude: Double, longitude: Double) async throws -> String? {
        var request = URLRequest(url: PostReader.baseURL.appending(path: "api/photo"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["name": name, "lat": latitude, "lng": longitude])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Answer.self, from: data).imageUrl
    }
}

// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Combine

@MainActor
final class CatalogLoader: ObservableObject {
    @Published private(set) var dramas: [Drama] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasMore = false
    @Published private(set) var error: String?
    /// A completed empty page and a failed attempt both wait for an explicit refresh or retry.
    var hasLoaded: Bool { offset != nil || (!isLoading && error != nil) }

    // Only a network response establishes a cursor. A cached first card is playable while we wait.
    private var offset: Int?
    private var generation = UUID()
    private var task: Task<Void, Never>?
    private var preloadedCovers = Set<String>()

    func beginStartup() {
        cancel()
        offset = nil
        hasMore = false
        dramas = []
        preloadedCovers.removeAll()
        isLoading = true
        error = nil
    }

    func showStartupDelay() {
        guard isLoading, task == nil, offset == nil else { return }
        error = "正在恢复登录状态，稍后自动加载推荐。"
    }

    func hydrateStartupCache(_ cached: [Drama]) {
        guard task == nil, offset == nil, dramas.isEmpty, let first = cached.first else { return }
        isLoading = true
        error = nil
        dramas = [first]
    }

    func loadBehindStartupCache(onComplete: (([Drama]?) -> Void)? = nil, fetch: @escaping () async throws -> DramaPage) {
        guard task == nil, offset == nil, !dramas.isEmpty else { return }
        request(onComplete: onComplete) { _ in try await fetch() }
    }

    func load(reset: Bool = false, onSuccess: (([Drama]) -> Void)? = nil, fetch: @escaping (Int) async throws -> DramaPage) {
        if reset {
            task?.cancel()
            dramas = []
            offset = nil
            hasMore = false
            preloadedCovers.removeAll()
        } else {
            // A failed initial request can still have one cached card. Retry it at offset zero.
            guard !isLoading, offset == nil || hasMore else { return }
        }
        request(onComplete: { if let dramas = $0 { onSuccess?(dramas) } }, fetch: fetch)
    }

    private func request(onComplete: (([Drama]?) -> Void)?, fetch: @escaping (Int) async throws -> DramaPage) {
        let ticket = UUID()
        generation = ticket
        let start = offset ?? 0
        let cachedID = offset == nil ? dramas.first?.id : nil
        isLoading = true
        error = nil
        task = Task { [weak self] in
            do {
                try Task.checkCancellation()
                var requested = start
                var page = try await fetch(requested)
                try Task.checkCancellation()
                guard let self, self.generation == ticket else { return }
                // Empty or all-duplicate pages with an advancing cursor are windows inside the
                // pool, not the end (红三方 pagination fix). Continue from the new cursor a
                // bounded number of times; a stationary cursor or explicit end still stops.
                var existing = Set(self.dramas.map(\.id))
                if let cachedID { existing.insert(cachedID) }
                var fresh = page.dramas.filter { existing.insert($0.id).inserted }
                var continuations = 0
                while fresh.isEmpty, page.hasMore, page.nextOffset > requested, continuations < 3 {
                    continuations += 1
                    requested = page.nextOffset
                    page = try await fetch(requested)
                    try Task.checkCancellation()
                    guard self.generation == ticket else { return }
                    fresh = page.dramas.filter { existing.insert($0.id).inserted }
                }
                self.dramas += fresh
                self.hasMore = page.hasMore && !fresh.isEmpty && page.nextOffset > requested
                self.offset = page.nextOffset
                self.task = nil
                self.isLoading = false
                onComplete?(self.dramas)
            } catch {
                guard let self, self.generation == ticket else { return }
                self.task = nil
                self.isLoading = false
                self.error = friendlyError(error)
                onComplete?(nil)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        generation = UUID()
        if isLoading { error = nil }
        isLoading = false
    }

    /// Call as a row appears. Requests the next page once it is within 12 of the end, so it is in the list before the
    /// user gets there. A failed page waits for the retry button, so a dead network cannot turn scrolling into a loop.
    func itemAppeared(_ drama: Drama, load: () -> Void) {
        guard let index = dramas.firstIndex(where: { $0.id == drama.id }) else { return }
        preloadCovers(after: index)
        guard hasMore, error == nil, !isLoading, index >= dramas.count - 12 else { return }
        load()
    }

    /// Fills URLCache, which AsyncImage reads, with the next covers (about 50 KB each, cacheable for a year).
    func preloadCovers(after index: Int) {
        guard dramas.indices.contains(index) else { return }
        #if targetEnvironment(macCatalyst)
        let coverPrefetchCount = 4
        #else
        let coverPrefetchCount = 9
        #endif
        for next in dramas[(index + 1)...].prefix(coverPrefetchCount) where preloadedCovers.insert(next.coverURL).inserted {
            guard let url = URL(string: next.coverURL), url.scheme == "https" else { continue }
            URLSession.shared.dataTask(with: url).resume()
        }
    }
}

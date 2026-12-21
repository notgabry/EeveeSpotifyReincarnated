import Combine
import Foundation
import MediaPlayer
import Network
import UIKit
#if canImport(EeveeSpotifyC)
import EeveeSpotifyC
#endif

// Saves songs for offline listening through the person's unstream server.
//
// Songs are queued from three places:
//   - Spotify finishing an offline download (Pixie's EeveeOfflineAudioTrackDownloaded),
//   - a song that has played for a while (optional),
//   - the "Save the song playing now" button in settings.
// One song is worked on at a time: the server already runs its own pool, and
// a phone that keeps a dozen polls alive gains nothing from it.

extension Notification.Name {
    static let eeveeUnstreamDownloadsChanged = Notification.Name("EeveeUnstreamDownloadsChanged")
}

/// Whether Pixie should report every finished Spotify download: offline lyrics
/// and unstream both listen to the same event.
func eeveeWantsSpotifyDownloadCompletions() -> Bool {
    let unstream = UserDefaults.unstreamOptions
    return UserDefaults.offlineLyricsEnabled || (unstream.isUsable && unstream.autoWithSpotifyDownloads)
}

struct UnstreamSong: Equatable {
    let key: String
    let trackId: String?
    let title: String
    let artists: [String]
    let album: String
    let durationMs: Int
    let coverURL: String?

    init(trackId: String?, title: String, artists: [String], album: String = "",
         durationMs: Int = 0, coverURL: String? = nil) {
        let cleanArtists = artists.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.trackId = trackId.flatMap { UnstreamLibrary.isSpotifyTrackId($0) ? $0 : nil }
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.artists = cleanArtists
        self.album = album.trimmingCharacters(in: .whitespacesAndNewlines)
        self.durationMs = max(0, durationMs)
        self.coverURL = coverURL
        self.key = UnstreamLibrary.key(trackId: self.trackId, title: self.title, artists: cleanArtists)
    }

    var displayName: String {
        artists.isEmpty ? title : "\(artists.joined(separator: ", ")) - \(title)"
    }
}

enum UnstreamItemState: Equatable {
    case waiting
    case starting
    /// The server is searching, downloading or converting; progress is 0...1.
    case serverWorking(stage: String, progress: Double)
    case transferring
    case saved
    case failed(String)

    var isActive: Bool {
        switch self {
        case .starting, .serverWorking, .transferring: return true
        default: return false
        }
    }
}

struct UnstreamQueueItem: Identifiable, Equatable {
    let song: UnstreamSong
    var state: UnstreamItemState
    var attempts: Int = 0
    var notBefore: Date = .distantPast
    var id: String { song.key }
}

final class UnstreamDownloadManager: ObservableObject {
    static let shared = UnstreamDownloadManager()

    /// Main thread only.
    @Published private(set) var items: [UnstreamQueueItem] = []

    let library = UnstreamLibrary.shared

    // The song being worked on.
    private var currentKey: String?
    private var currentJob: (api: UnstreamAPI, jobId: String)?
    private var currentTask: URLSessionTask?
    private var generation = 0
    private var wakeTimer: Timer?

    // Network state, for the Wi-Fi only setting.
    private let pathMonitor = NWPathMonitor()
    private var onUnmeteredNetwork = true
    private var hasNetwork = true

    // Auto-save of songs that play.
    private var playTimer: Timer?
    private var playedTrackId: String?
    private var playedSeconds: Double = 0
    private var lastPlayTick: Date?

    private var observers: [NSObjectProtocol] = []
    private var cachedSession: (key: String, session: URLSession)?

    private static let maxAttempts = 3
    private static let pollInterval: TimeInterval = 1.5
    private static let serverDeadline: TimeInterval = 15 * 60
    private static let maxFinishedItems = 60

    private init() {}

    // MARK: - Lifecycle

    func start() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.start() }
            return
        }
        guard observers.isEmpty else { return }

        observers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name("EeveeOfflineAudioTrackDownloaded"), object: nil, queue: .main
        ) { [weak self] note in
            guard let uri = note.userInfo?["uri"] as? String else { return }
            self?.spotifyDownloadFinished(uri: uri)
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.applyOptions()
        })

        pathMonitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                self.hasNetwork = path.status == .satisfied
                self.onUnmeteredNetwork = path.status == .satisfied && !path.isExpensive
                    && !path.usesInterfaceType(.cellular)
                self.pump()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "EeveeSpotify.Unstream.Path"))

        DispatchQueue.global(qos: .utility).async { [library = self.library] in
            let pruned = library.pruneMissingFiles()
            if pruned > 0 { writeDebugLog("[Unstream] forgot \(pruned) song(s) deleted from Files") }
        }
        applyOptions()
        writeDebugLog("[Unstream] started; server set: \(UserDefaults.unstreamOptions.baseURL != nil)")
    }

    /// Call after the settings change.
    func applyOptions() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.applyOptions() }
            return
        }
        let options = UserDefaults.unstreamOptions
        if options.isUsable && options.autoWithSpotifyDownloads {
            EeveePixieObserveDownloadCompletion(true)
        } else if !UserDefaults.offlineLyricsEnabled {
            EeveePixieObserveDownloadCompletion(false)
        }

        if options.isUsable && options.autoOnPlay {
            if playTimer == nil {
                let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.playTick() }
                RunLoop.main.add(timer, forMode: .common)
                playTimer = timer
            }
        } else {
            playTimer?.invalidate()
            playTimer = nil
            playedTrackId = nil
            playedSeconds = 0
        }

        if !options.isUsable {
            cancelAll()
        } else {
            pump()
        }
    }

    // MARK: - Queueing

    /// Adds a song. Songs already saved are skipped unless `force`.
    func enqueue(_ song: UnstreamSong, userInitiated: Bool, force: Bool = false) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.enqueue(song, userInitiated: userInitiated, force: force) }
            return
        }
        guard !song.title.isEmpty else { return }
        let options = UserDefaults.unstreamOptions
        guard options.isUsable else {
            if userInitiated {
                PopUpHelper.showPopUp(message: "unstream_not_configured".localized, buttonText: "OK")
            }
            return
        }
        if !force && library.isSaved(song.key) {
            if userInitiated {
                PopUpHelper.showPopUp(message: "unstream_already_saved".localized, buttonText: "OK")
            }
            return
        }
        if let index = items.firstIndex(where: { $0.song.key == song.key }) {
            switch items[index].state {
            case .failed, .saved:
                items[index].state = .waiting
                items[index].attempts = 0
                items[index].notBefore = .distantPast
            default:
                return
            }
        } else {
            items.append(UnstreamQueueItem(song: song, state: .waiting))
        }
        writeDebugLog("[Unstream] queued \(song.key) (\(userInitiated ? "manual" : "automatic"))")
        trimFinished()
        changed()
        pump()
    }

    /// The song Spotify is playing now, as far as the lock screen knows it.
    func currentSong() -> UnstreamSong? {
        guard let info = MPNowPlayingInfoCenter.default().nowPlayingInfo,
              let title = info[MPMediaItemPropertyTitle] as? String, !title.isEmpty else { return nil }
        let artist = info[MPMediaItemPropertyArtist] as? String ?? ""
        let album = info[MPMediaItemPropertyAlbumTitle] as? String ?? ""
        let duration = (info[MPMediaItemPropertyPlaybackDuration] as? NSNumber)?.doubleValue ?? 0
        let trackId = KaraokePlaybackTracker.shared.playerReportedTrackId()
        return UnstreamSong(trackId: trackId, title: title, artists: Self.splitArtists(artist),
                            album: album, durationMs: Int(duration * 1000))
    }

    func saveCurrentSong() {
        guard let song = currentSong() else {
            PopUpHelper.showPopUp(message: "unstream_nothing_playing".localized, buttonText: "OK")
            return
        }
        enqueue(song, userInitiated: true)
    }

    func retryFailed() {
        var any = false
        for index in items.indices {
            if case .failed = items[index].state {
                items[index].state = .waiting
                items[index].attempts = 0
                items[index].notBefore = .distantPast
                any = true
            }
        }
        if any { changed(); pump() }
    }

    func clearFinished() {
        items.removeAll { item in
            switch item.state {
            case .saved, .failed: return true
            default: return false
            }
        }
        changed()
    }

    /// Stops the song in progress and drops every song still waiting.
    func cancelAll() {
        generation += 1
        currentTask?.cancel()
        if let job = currentJob { job.api.cancel(job.jobId) }
        currentTask = nil
        currentJob = nil
        currentKey = nil
        wakeTimer?.invalidate()
        wakeTimer = nil
        let before = items.count
        items.removeAll { item in
            if case .saved = item.state { return false }
            if case .failed = item.state { return false }
            return true
        }
        if before != items.count {
            writeDebugLog("[Unstream] cancelled \(before - items.count) song(s)")
            changed()
        }
    }

    func deleteAllSaved() {
        DispatchQueue.global(qos: .userInitiated).async { [library = self.library] in
            library.removeAll()
            DispatchQueue.main.async {
                self.items.removeAll { $0.state == .saved }
                self.changed()
            }
        }
    }

    var pendingCount: Int {
        items.filter { $0.state == .waiting || $0.state.isActive }.count
    }

    // MARK: - Triggers

    private func spotifyDownloadFinished(uri: String) {
        let options = UserDefaults.unstreamOptions
        guard options.isUsable, options.autoWithSpotifyDownloads,
              let trackId = UnstreamLibrary.trackId(fromURI: uri),
              !library.isSaved(trackId),
              !items.contains(where: { $0.song.key == trackId && ($0.state == .waiting || $0.state.isActive) })
        else { return }
        resolveMetadata(trackId: trackId, attempt: 0)
    }

    /// Title and artist for a Spotify download: Pixie's catalog first, then
    /// Spotify's own metadata service. The catalog is written a moment after
    /// the download event, so a miss is asked again a few times.
    private func resolveMetadata(trackId: String, attempt: Int) {
        if let row = EeveeOfflineLyricsDownloader.pixieCatalogMetadata(trackId: trackId) {
            enqueue(UnstreamSong(trackId: trackId, title: row.title, artists: Self.splitArtists(row.artist)),
                    userInitiated: false)
            return
        }
        EeveePixieFetchLyricsMetadata("spotify:track:\(trackId)") { [weak self] row in
            DispatchQueue.main.async {
                guard let self else { return }
                if let title = row?["name"] as? String, let artist = row?["artist_name"] as? String,
                   !title.isEmpty, !artist.isEmpty {
                    self.enqueue(UnstreamSong(trackId: trackId, title: title, artists: Self.splitArtists(artist)),
                                 userInitiated: false)
                } else if attempt < 3 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Double(5 * (attempt + 1))) {
                        self.resolveMetadata(trackId: trackId, attempt: attempt + 1)
                    }
                } else {
                    writeDebugLog("[Unstream] no title/artist for \(trackId); not saved")
                }
            }
        }
    }

    /// Every 5 s while auto-save on play is on: a song that has played long
    /// enough is queued. Only Spotify catalog tracks count: a local file (one
    /// of ours, played back) or a podcast has no track id here.
    private func playTick() {
        let now = Date()
        defer { lastPlayTick = now }
        let tracker = KaraokePlaybackTracker.shared
        guard let trackId = tracker.playerReportedTrackId() else {
            playedTrackId = nil
            playedSeconds = 0
            return
        }
        if trackId != playedTrackId {
            playedTrackId = trackId
            playedSeconds = 0
            return
        }
        guard tracker.isPlaying(), let last = lastPlayTick else { return }
        let before = playedSeconds
        playedSeconds += min(now.timeIntervalSince(last), 10)
        let delay = max(5, UserDefaults.unstreamOptions.autoOnPlayDelay)
        guard before < delay, playedSeconds >= delay else { return }
        guard !library.isSaved(trackId),
              let song = currentSong(), song.trackId == trackId else { return }
        enqueue(song, userInitiated: false)
    }

    /// "A, B & C" as one string from Spotify -> ["A", "B", "C"].
    static func splitArtists(_ artist: String) -> [String] {
        let parts = artist.components(separatedBy: ", ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? [artist] : parts
    }

    // MARK: - Worker

    private func pump() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.pump() }
            return
        }
        guard currentKey == nil else { return }
        let options = UserDefaults.unstreamOptions
        guard options.isUsable, hasNetwork else { return }
        if options.wifiOnly && !onUnmeteredNetwork { return }

        let now = Date()
        let waiting = items.indices.filter { items[$0].state == .waiting }
        guard !waiting.isEmpty else { return }
        guard let index = waiting.first(where: { items[$0].notBefore <= now }) else {
            // Only songs waiting out a retry delay: come back for the first.
            let next = waiting.map { items[$0].notBefore }.min() ?? now
            scheduleWake(at: next)
            return
        }
        guard let api = makeAPI(options) else { return }
        run(index: index, api: api, options: options)
    }

    private func scheduleWake(at date: Date) {
        wakeTimer?.invalidate()
        let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            self?.wakeTimer = nil
            self?.pump()
        }
        RunLoop.main.add(timer, forMode: .common)
        wakeTimer = timer
    }

    private func makeAPI(_ options: UnstreamOptions) -> UnstreamAPI? {
        guard let baseURL = options.baseURL else { return nil }
        let sessionKey = "\(options.wifiOnly)"
        let session: URLSession
        if let cached = cachedSession, cached.key == sessionKey {
            session = cached.session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.allowsCellularAccess = !options.wifiOnly
            configuration.allowsExpensiveNetworkAccess = !options.wifiOnly
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.httpAdditionalHeaders = ["User-Agent": "EeveeSpotify-Unstream/1"]
            session = URLSession(configuration: configuration)
            cachedSession?.session.finishTasksAndInvalidate()
            cachedSession = (sessionKey, session)
        }
        return UnstreamAPI(baseURL: baseURL, session: session)
    }

    private func run(index: Int, api: UnstreamAPI, options: UnstreamOptions) {
        generation += 1
        let generation = self.generation
        let song = items[index].song
        currentKey = song.key
        setState(.starting, for: song.key)

        let request = UnstreamSongRequest(
            title: song.title,
            artists: song.artists,
            album: song.album,
            durationMs: song.durationMs,
            coverURL: song.coverURL,
            sourceURL: nil,
            quality: options.quality,
            lyrics: options.embedLyrics
        )
        currentTask = api.startSong(request) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                switch result {
                case let .failure(error):
                    self.finish(song, result: .failure(error))
                case let .success(started):
                    guard let track = started.tracks.first else {
                        self.finish(song, result: .failure(.badResponse))
                        return
                    }
                    self.currentJob = (api, started.jobId)
                    writeDebugLog("[Unstream] \(song.key): server job \(started.jobId)")
                    self.poll(song: song, api: api, jobId: started.jobId, trackId: track.id,
                              quality: options.quality, deadline: Date().addingTimeInterval(Self.serverDeadline),
                              failures: 0, generation: generation)
                }
            }
        }
    }

    private func poll(song: UnstreamSong, api: UnstreamAPI, jobId: String, trackId: String,
                      quality: UnstreamQuality, deadline: Date, failures: Int, generation: Int) {
        currentTask = api.job(jobId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                func again(failures: Int) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.pollInterval * Double(failures + 1)) {
                        guard self.generation == generation else { return }
                        self.poll(song: song, api: api, jobId: jobId, trackId: trackId, quality: quality,
                                  deadline: deadline, failures: failures, generation: generation)
                    }
                }
                switch result {
                case let .failure(error):
                    // A server restart forgets its jobs (404): start over, not poll forever.
                    if error.isTransient && failures < 5 && Date() < deadline {
                        again(failures: failures + 1)
                    } else {
                        self.finish(song, result: .failure(error))
                    }
                case let .success(job):
                    guard let track = job.track(trackId) else {
                        self.finish(song, result: .failure(.badResponse))
                        return
                    }
                    if track.isDone {
                        self.transfer(song: song, api: api, jobId: jobId, trackId: trackId,
                                      reportedExt: track.ext, quality: quality, generation: generation)
                    } else if track.isFailed {
                        self.finish(song, result: .failure(.trackFailed(track.error ?? "")))
                    } else if Date() >= deadline {
                        api.cancel(jobId)
                        self.finish(song, result: .failure(.timedOut))
                    } else {
                        self.setState(.serverWorking(stage: track.status, progress: track.progress), for: song.key)
                        again(failures: 0)
                    }
                }
            }
        }
    }

    private func transfer(song: UnstreamSong, api: UnstreamAPI, jobId: String, trackId: String,
                          reportedExt: String?, quality: UnstreamQuality, generation: Int) {
        setState(.transferring, for: song.key)
        let library = self.library
        currentTask = api.downloadFile(jobId: jobId, trackId: trackId) { [weak self] result in
            // Still on URLSession's queue: the file is moved here, off main.
            let outcome: Result<UnstreamLibrary.Entry, UnstreamError>
            switch result {
            case let .failure(error):
                outcome = .failure(error)
            case let .success(file):
                let ext = UnstreamLibrary.fileExtension(suggestedName: file.suggestedName, reported: reportedExt)
                do {
                    let entry = try library.store(downloadedFile: file.url, key: song.key, title: song.title,
                                                  artists: song.artists, album: song.album, ext: ext,
                                                  quality: quality.rawValue)
                    outcome = .success(entry)
                } catch {
                    try? FileManager.default.removeItem(at: file.url)
                    outcome = .failure(.transport("could not save the file: \(error.localizedDescription)"))
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if self.generation != generation {
                    // Cancelled while the file was arriving: keep what was saved, it is complete.
                    if case .success = outcome { self.changed() }
                    return
                }
                self.finish(song, result: outcome)
            }
        }
    }

    private func finish(_ song: UnstreamSong, result: Result<UnstreamLibrary.Entry, UnstreamError>) {
        currentKey = nil
        currentJob = nil
        currentTask = nil
        guard let index = items.firstIndex(where: { $0.song.key == song.key }) else {
            pump()
            return
        }
        switch result {
        case let .success(entry):
            items[index].state = .saved
            writeDebugLog("[Unstream] saved \(song.key) as \(entry.fileName) (\(entry.bytes) bytes)")
        case let .failure(error):
            items[index].attempts += 1
            if error == .cancelled {
                items[index].state = .failed(error.description)
            } else if error.isTransient && items[index].attempts < Self.maxAttempts {
                items[index].state = .waiting
                items[index].notBefore = Date().addingTimeInterval(20 * Double(items[index].attempts))
                writeDebugLog("[Unstream] \(song.key): \(error) — trying again later")
            } else {
                items[index].state = .failed(error.description)
                writeDebugLog("[Unstream] \(song.key) failed: \(error)")
            }
        }
        changed()
        pump()
    }

    private func setState(_ state: UnstreamItemState, for key: String) {
        guard let index = items.firstIndex(where: { $0.song.key == key }), items[index].state != state else { return }
        items[index].state = state
        changed()
    }

    /// Keeps the list from growing without bound on a long session.
    private func trimFinished() {
        let finished = items.indices.filter { items[$0].state == .saved }
        guard finished.count > Self.maxFinishedItems else { return }
        let drop = Set(finished.prefix(finished.count - Self.maxFinishedItems))
        items = items.enumerated().filter { !drop.contains($0.offset) }.map { $0.element }
    }

    private func changed() {
        NotificationCenter.default.post(name: .eeveeUnstreamDownloadsChanged, object: self)
    }
}

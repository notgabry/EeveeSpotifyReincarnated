import Foundation

// Client for an unstream server (https://github.com/amiralibg/unstream).
//
// unstream resolves a song by its metadata, finds the audio on YouTube or
// SoundCloud with yt-dlp, encodes it and tags it. The flow used here is the
// one its own player uses for "save the song I'm listening to":
//
//   POST /api/download/song                 -> { job_id, tracks: [{ id }] }
//   GET  /api/jobs/{job_id}                 -> progress of every track
//   GET  /api/jobs/{job_id}/tracks/{id}/file -> the finished, tagged file
//
// Foundation only, so it can be compiled into a plain swiftc test binary.

enum UnstreamQuality: String, Codable, CaseIterable, Equatable {
    case kbps128 = "128"
    case kbps192 = "192"
    case kbps320 = "320"
    case original

    var label: String {
        switch self {
        case .kbps128: return "128 kbps"
        case .kbps192: return "192 kbps"
        case .kbps320: return "320 kbps"
        case .original: return "Original"
        }
    }
}

struct UnstreamSongRequest: Codable, Equatable {
    var title: String
    var artists: [String]
    var album: String
    var durationMs: Int
    var coverURL: String?
    var sourceURL: String?
    var quality: UnstreamQuality
    var lyrics: Bool

    enum CodingKeys: String, CodingKey {
        case title, artists, album, quality, lyrics
        case durationMs = "duration_ms"
        case coverURL = "cover_url"
        case sourceURL = "source_url"
    }
}

struct UnstreamJobStarted: Decodable, Equatable {
    struct Track: Decodable, Equatable {
        let id: String
        let title: String?
    }

    let jobId: String
    let name: String?
    let tracks: [Track]

    enum CodingKeys: String, CodingKey {
        case jobId = "job_id"
        case name, tracks
    }
}

struct UnstreamTrackStatus: Decodable, Equatable {
    let id: String
    /// queued | searching | downloading | converting | tagging | done | error | cancelled
    let status: String
    let progress: Double
    let error: String?
    let errorKind: String?
    let ext: String?

    enum CodingKeys: String, CodingKey {
        case id, status, progress, error, ext
        case errorKind = "error_kind"
    }

    init(id: String, status: String, progress: Double = 0, error: String? = nil,
         errorKind: String? = nil, ext: String? = nil) {
        self.id = id
        self.status = status
        self.progress = progress
        self.error = error
        self.errorKind = errorKind
        self.ext = ext
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        status = (try? c.decode(String.self, forKey: .status)) ?? "queued"
        progress = (try? c.decode(Double.self, forKey: .progress)) ?? 0
        error = try? c.decode(String.self, forKey: .error)
        errorKind = try? c.decode(String.self, forKey: .errorKind)
        ext = try? c.decode(String.self, forKey: .ext)
    }

    var isDone: Bool { status == "done" }
    var isFailed: Bool { status == "error" || status == "cancelled" }
    var isSettled: Bool { isDone || isFailed }
}

struct UnstreamJobStatus: Decodable, Equatable {
    let id: String
    let name: String?
    let tracks: [UnstreamTrackStatus]
    let finished: Bool

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try? c.decode(String.self, forKey: .name)
        tracks = (try? c.decode([UnstreamTrackStatus].self, forKey: .tracks)) ?? []
        finished = (try? c.decode(Bool.self, forKey: .finished)) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case id, name, tracks, finished
    }

    func track(_ id: String) -> UnstreamTrackStatus? {
        tracks.first { $0.id == id }
    }
}

enum UnstreamError: Error, Equatable, CustomStringConvertible {
    case notConfigured
    case invalidServerURL
    case http(status: Int, detail: String?)
    case badResponse
    case trackFailed(String)
    case timedOut
    case cancelled
    case transport(String)

    var description: String {
        switch self {
        case .notConfigured: return "no unstream server is set"
        case .invalidServerURL: return "the unstream server address is not a valid http(s) URL"
        case let .http(status, detail):
            if let detail, !detail.isEmpty { return "server answered \(status): \(detail)" }
            return "server answered \(status)"
        case .badResponse: return "the server's answer could not be read"
        case let .trackFailed(reason): return reason.isEmpty ? "the server could not download this song" : reason
        case .timedOut: return "the server took too long to finish the song"
        case .cancelled: return "cancelled"
        case let .transport(message): return message
        }
    }

    /// Worth asking again later: the server or the network may be back by then.
    var isTransient: Bool {
        switch self {
        case .timedOut, .transport: return true
        case let .http(status, _): return status == 429 || status >= 500
        default: return false
        }
    }
}

final class UnstreamAPI {
    let baseURL: URL
    private let session: URLSession

    init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    /// Accepts what a person types: "192.168.1.5:8080", "music.example.com",
    /// "https://host/unstream/". Returns nil for anything that is not http(s).
    static func normalizedBaseURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") {
            if text.contains("://") { return nil }
            text = "http://" + text
        }
        while text.hasSuffix("/") { text.removeLast() }
        // The API lives under /api; people often paste the API URL itself.
        if text.lowercased().hasSuffix("/api") { text.removeLast(4) }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.query == nil, components.fragment == nil
        else { return nil }
        return components.url
    }

    func endpoint(_ path: String) -> URL {
        var url = baseURL
        for part in path.split(separator: "/") {
            url.appendPathComponent(String(part))
        }
        return url
    }

    /// FastAPI puts its message in {"detail": "..."}; validation errors use a list.
    static func errorDetail(from data: Data?) -> String? {
        guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let detail = json["detail"] as? String { return detail }
        if let list = json["detail"] as? [[String: Any]] {
            let messages = list.compactMap { $0["msg"] as? String }
            return messages.isEmpty ? nil : messages.joined(separator: "; ")
        }
        return nil
    }

    static func mapTransportError(_ error: Error) -> UnstreamError {
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return .cancelled }
            if urlError.code == .timedOut { return .timedOut }
        }
        return .transport((error as NSError).localizedDescription)
    }

    // MARK: - Requests

    /// GET /health — {"status": "ok"} on a running server.
    @discardableResult
    func health(completion: @escaping (Result<Void, UnstreamError>) -> Void) -> URLSessionTask {
        var request = URLRequest(url: endpoint("health"))
        request.timeoutInterval = 8
        return data(request) { result in
            completion(result.map { _ in () })
        }
    }

    @discardableResult
    func startSong(_ song: UnstreamSongRequest,
                   completion: @escaping (Result<UnstreamJobStarted, UnstreamError>) -> Void) -> URLSessionTask? {
        var request = URLRequest(url: endpoint("api/download/song"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONEncoder().encode(song)
        } catch {
            completion(.failure(.badResponse))
            return nil
        }
        return decoded(request, as: UnstreamJobStarted.self, completion: completion)
    }

    @discardableResult
    func job(_ jobId: String,
             completion: @escaping (Result<UnstreamJobStatus, UnstreamError>) -> Void) -> URLSessionTask {
        var request = URLRequest(url: endpoint("api/jobs/\(jobId)"))
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return decoded(request, as: UnstreamJobStatus.self, completion: completion)
    }

    /// Asks the server to stop a job; the answer is not needed.
    func cancel(_ jobId: String) {
        var request = URLRequest(url: endpoint("api/jobs/\(jobId)/cancel"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        session.dataTask(with: request).resume()
    }

    /// Downloads the finished file to a temporary location the caller must move.
    @discardableResult
    func downloadFile(jobId: String, trackId: String,
                      completion: @escaping (Result<(url: URL, suggestedName: String?), UnstreamError>) -> Void) -> URLSessionTask {
        var request = URLRequest(url: endpoint("api/jobs/\(jobId)/tracks/\(trackId)/file"))
        request.timeoutInterval = 120
        let task = session.downloadTask(with: request) { location, response, error in
            if let error {
                completion(.failure(Self.mapTransportError(error)))
                return
            }
            guard let http = response as? HTTPURLResponse, let location else {
                completion(.failure(.badResponse))
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                let body = try? Data(contentsOf: location)
                completion(.failure(.http(status: http.statusCode, detail: Self.errorDetail(from: body))))
                return
            }
            // The temporary file is removed when this handler returns: move it first.
            let kept = FileManager.default.temporaryDirectory
                .appendingPathComponent("unstream-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(at: location, to: kept)
            } catch {
                completion(.failure(.transport("could not keep the downloaded file: \(error.localizedDescription)")))
                return
            }
            completion(.success((kept, http.suggestedFilename)))
        }
        task.resume()
        return task
    }

    // MARK: - Plumbing

    private func data(_ request: URLRequest, completion: @escaping (Result<Data, UnstreamError>) -> Void) -> URLSessionTask {
        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(Self.mapTransportError(error)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(.badResponse))
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                completion(.failure(.http(status: http.statusCode, detail: Self.errorDetail(from: data))))
                return
            }
            completion(.success(data ?? Data()))
        }
        task.resume()
        return task
    }

    private func decoded<T: Decodable>(_ request: URLRequest, as type: T.Type,
                                       completion: @escaping (Result<T, UnstreamError>) -> Void) -> URLSessionTask {
        data(request) { result in
            switch result {
            case let .failure(error):
                completion(.failure(error))
            case let .success(data):
                guard let value = try? JSONDecoder().decode(T.self, from: data) else {
                    completion(.failure(.badResponse))
                    return
                }
                completion(.success(value))
            }
        }
    }
}

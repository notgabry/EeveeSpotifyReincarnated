import Foundation

func check(_ value: Bool, _ message: String) { if !value { fatalError(message) } }

// MARK: Server address

check(UnstreamAPI.normalizedBaseURL("192.168.1.10:8080")?.absoluteString == "http://192.168.1.10:8080",
      "bare host:port should default to http")
check(UnstreamAPI.normalizedBaseURL(" https://music.example.com/ ")?.absoluteString == "https://music.example.com",
      "whitespace and trailing slash should be dropped")
check(UnstreamAPI.normalizedBaseURL("https://music.example.com/api/")?.absoluteString == "https://music.example.com",
      "a pasted /api suffix should be removed")
check(UnstreamAPI.normalizedBaseURL("https://host/unstream")?.absoluteString == "https://host/unstream",
      "a sub-path deployment should be kept")
check(UnstreamAPI.normalizedBaseURL("ftp://host") == nil, "non-http schemes must be rejected")
check(UnstreamAPI.normalizedBaseURL("") == nil, "empty address must be rejected")
check(UnstreamAPI.normalizedBaseURL("http://") == nil, "an address without a host must be rejected")

let api = UnstreamAPI(baseURL: URL(string: "https://host/unstream")!)
check(api.endpoint("api/jobs/abc/tracks/def/file").absoluteString == "https://host/unstream/api/jobs/abc/tracks/def/file",
      "endpoints must stay under the base path")

// MARK: Wire format

let song = UnstreamSongRequest(title: "Song", artists: ["A", "B"], album: "Album", durationMs: 201000,
                               coverURL: nil, sourceURL: nil, quality: .kbps320, lyrics: true)
let body = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(song)) as! [String: Any]
check(body["duration_ms"] as? Int == 201000, "duration must use the server's snake_case key")
check(body["quality"] as? String == "320", "quality must be sent as the server's raw value")
check(body["lyrics"] as? Bool == true, "lyrics flag missing")
check((body["artists"] as? [String]) == ["A", "B"], "artists must be a list")
check(UnstreamQuality.original.rawValue == "original", "original quality must match the server")

let started = try! JSONDecoder().decode(UnstreamJobStarted.self, from: Data("""
{"job_id":"j1","name":"A - Song","tracks":[{"id":"t1","title":"Song"}]}
""".utf8))
check(started.jobId == "j1" && started.tracks.first?.id == "t1", "job start answer not decoded")

let job = try! JSONDecoder().decode(UnstreamJobStatus.self, from: Data("""
{"id":"j1","name":"A - Song","quality":"320","dir":"/x","tracks":[
 {"id":"t1","status":"downloading","progress":0.42,"error":null,"error_kind":null,"ext":null,"path":null}
],"done":0,"failed":0,"cancelled":0,"total":1,"finished":false}
""".utf8))
check(job.track("t1")?.status == "downloading", "track status not decoded")
check(abs((job.track("t1")?.progress ?? 0) - 0.42) < 0.0001, "progress not decoded")
check(job.track("t1")?.isSettled == false, "a downloading track is not settled")
check(job.finished == false, "finished flag not decoded")

let failed = try! JSONDecoder().decode(UnstreamTrackStatus.self, from: Data("""
{"id":"t1","status":"error","progress":0,"error":"No match found","error_kind":"no_match"}
""".utf8))
check(failed.isFailed && failed.error == "No match found", "failed track not recognized")

check(UnstreamAPI.errorDetail(from: Data(#"{"detail":"Too many downloads at once"}"#.utf8)) == "Too many downloads at once",
      "FastAPI string detail not read")
check(UnstreamAPI.errorDetail(from: Data(#"{"detail":[{"msg":"field required"}]}"#.utf8)) == "field required",
      "FastAPI validation detail not read")
check(UnstreamError.http(status: 503, detail: nil).isTransient, "5xx should be retried")
check(UnstreamError.http(status: 429, detail: nil).isTransient, "429 should be retried")
check(!UnstreamError.http(status: 400, detail: nil).isTransient, "400 is final")
check(!UnstreamError.trackFailed("x").isTransient, "a failed track is final")

// MARK: Names and keys

check(UnstreamLibrary.fileName(title: "Song", artists: ["A", "B"], ext: "mp3") == "A, B - Song.mp3", "basic name")
check(UnstreamLibrary.fileName(title: "AC/DC: Live?", artists: ["X"], ext: "mp3") == "X - AC_DC_ Live_.mp3",
      "reserved characters must be replaced")
check(UnstreamLibrary.fileName(title: "...hidden", artists: [], ext: ".M4A") == "hidden.m4a",
      "leading dots and extension case")
check(UnstreamLibrary.fileName(title: "  ", artists: [" "], ext: "mp3") == "Unknown.mp3", "empty metadata")
let long = UnstreamLibrary.fileName(title: String(repeating: "é", count: 300), artists: ["A"], ext: "mp3")
check(long.utf8.count <= 190, "long names must be shortened")
check(UnstreamLibrary.fileExtension(suggestedName: "A - B.opus", reported: "mp3") == "opus", "suggested name wins")
check(UnstreamLibrary.fileExtension(suggestedName: nil, reported: "m4a") == "m4a", "reported ext fallback")
check(UnstreamLibrary.fileExtension(suggestedName: "weird.exe", reported: nil) == "mp3", "unknown ext defaults to mp3")

check(UnstreamLibrary.trackId(fromURI: "spotify:track:4uLU6hMCjMI75M1A2tKUQC") == "4uLU6hMCjMI75M1A2tKUQC", "uri parse")
check(UnstreamLibrary.trackId(fromURI: "spotify:local:a:b:c:1") == nil, "local files have no track id")
check(UnstreamLibrary.trackId(fromURI: "spotify:episode:4uLU6hMCjMI75M1A2tKUQC") == nil, "episodes are not tracks")
check(UnstreamLibrary.key(trackId: "4uLU6hMCjMI75M1A2tKUQC", title: "x", artists: []) == "4uLU6hMCjMI75M1A2tKUQC",
      "the Spotify id is the key")
check(UnstreamLibrary.key(trackId: nil, title: "Song  Title", artists: ["A"]) == "meta:a - song title",
      "metadata key must be normalized")

// MARK: Library on disk

let root = FileManager.default.temporaryDirectory.appendingPathComponent("unstream-test-\(UUID().uuidString)")
let audio = root.appendingPathComponent("Documents")
let index = root.appendingPathComponent("Support/index.json")

func tempFile(_ text: String) -> URL {
    let url = root.appendingPathComponent("tmp-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: url)
    return url
}

let library = UnstreamLibrary(audioDirectory: audio, indexURL: index)
let first = try! library.store(downloadedFile: tempFile("one"), key: "k1", title: "Song", artists: ["A"],
                               album: "", ext: "mp3", quality: "320")
check(first.fileName == "A - Song.mp3" && first.bytes == 3, "stored entry")
check(library.isSaved("k1"), "stored song must be saved")
let second = try! library.store(downloadedFile: tempFile("two"), key: "k2", title: "Song", artists: ["A"],
                                album: "", ext: "mp3", quality: "320")
check(second.fileName == "A - Song (2).mp3", "a name clash must get a suffix")

// A fresh instance reads the same index back.
let reloaded = UnstreamLibrary(audioDirectory: audio, indexURL: index)
check(reloaded.allEntries.count == 2 && reloaded.totalBytes == 6, "index must persist")

// A file deleted from Files is forgotten.
try! FileManager.default.removeItem(at: audio.appendingPathComponent(second.fileName))
check(!reloaded.isSaved("k2"), "a deleted file is not saved")
check(reloaded.pruneMissingFiles() == 1 && reloaded.allEntries.count == 1, "prune must drop missing files")

// Replacing a key removes its old file.
let replaced = try! reloaded.store(downloadedFile: tempFile("three!"), key: "k1", title: "Song", artists: ["A"],
                                   album: "", ext: "opus", quality: "original")
check(replaced.fileName == "A - Song.opus", "replacement name")
check(!FileManager.default.fileExists(atPath: audio.appendingPathComponent("A - Song.mp3").path),
      "the replaced file must be removed")

// removeAll only touches files it saved.
let foreign = audio.appendingPathComponent("my own song.mp3")
try! Data("mine".utf8).write(to: foreign)
reloaded.removeAll()
check(reloaded.allEntries.isEmpty, "removeAll must clear the index")
check(FileManager.default.fileExists(atPath: foreign.path), "removeAll must not delete files it did not save")

try? FileManager.default.removeItem(at: root)
print("UnstreamDownloads tests passed")

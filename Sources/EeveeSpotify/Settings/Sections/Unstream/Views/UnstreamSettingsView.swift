import SwiftUI

struct UnstreamSettingsView: View {
    @State private var options = UserDefaults.unstreamOptions
    @State private var serverText = UserDefaults.unstreamOptions.serverURL
    @State private var connection: ConnectionState = .unknown
    @State private var savedCount = UnstreamLibrary.shared.allEntries.count
    @State private var savedBytes = UnstreamLibrary.shared.totalBytes
    @ObservedObject private var manager = UnstreamDownloadManager.shared

    private enum ConnectionState: Equatable {
        case unknown, checking, ok, failed(String)
    }

    var body: some View {
        List {
            serverSection
            qualitySection
            automaticSection
            actionsSection
            if !manager.items.isEmpty { queueSection }
            librarySection
        }
        .listStyle(InsetGroupedListStyle())
        .onChange(of: options) { newValue in
            UserDefaults.unstreamOptions = newValue
            UnstreamDownloadManager.shared.applyOptions()
        }
        .onReceive(NotificationCenter.default.publisher(for: .eeveeUnstreamDownloadsChanged)) { _ in
            refreshLibraryStats()
        }
        .onAppear(perform: refreshLibraryStats)
    }

    // MARK: - Sections

    private var serverSection: some View {
        Section(footer: Text("unstream_server_footer".localized)) {
            Toggle("unstream_enable".localized, isOn: $options.enabled)
            VStack(alignment: .leading, spacing: 4) {
                Text("unstream_server_url".localized)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                TextField("http://192.168.1.10:8080", text: $serverText, onCommit: commitServer)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .textContentType(.URL)
            }
            .padding(.vertical, 2)
            if !serverText.isEmpty && UnstreamAPI.normalizedBaseURL(serverText) == nil {
                Text("unstream_server_invalid".localized)
                    .font(.footnote)
                    .foregroundColor(.red)
            }
            Button(action: testConnection) {
                HStack {
                    Text("unstream_test_connection".localized)
                    Spacer()
                    connectionBadge
                }
            }
            .disabled(UnstreamAPI.normalizedBaseURL(serverText) == nil || connection == .checking)
        }
    }

    @ViewBuilder
    private var connectionBadge: some View {
        switch connection {
        case .unknown:
            EmptyView()
        case .checking:
            ProgressView()
        case .ok:
            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case let .failed(message):
            HStack(spacing: 4) {
                Image(systemName: "xmark.octagon.fill").foregroundColor(.red)
                Text(message)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private var qualitySection: some View {
        Section(header: Text("unstream_quality".localized),
                footer: Text("unstream_quality_footer".localized)) {
            Picker("unstream_quality".localized, selection: $options.quality) {
                ForEach(UnstreamQuality.allCases, id: \.self) { quality in
                    Text(quality == .original ? "unstream_quality_original".localized : quality.label).tag(quality)
                }
            }
            .pickerStyle(SegmentedPickerStyle())
            Toggle("unstream_embed_lyrics".localized, isOn: $options.embedLyrics)
            Toggle("unstream_wifi_only".localized, isOn: $options.wifiOnly)
        }
        .disabled(!options.enabled)
    }

    private var automaticSection: some View {
        Section(header: Text("unstream_automatic".localized),
                footer: Text("unstream_automatic_footer".localized)) {
            Toggle("unstream_auto_spotify_downloads".localized, isOn: $options.autoWithSpotifyDownloads)
            Toggle("unstream_auto_on_play".localized, isOn: $options.autoOnPlay)
            if options.autoOnPlay {
                Stepper(value: $options.autoOnPlayDelay, in: 5...120, step: 5) {
                    Text(String(format: "unstream_auto_on_play_delay".localized, Int(options.autoOnPlayDelay)))
                }
            }
        }
        .disabled(!options.enabled)
    }

    private var actionsSection: some View {
        Section {
            Button {
                commitServer()
                UnstreamDownloadManager.shared.saveCurrentSong()
            } label: {
                Label("unstream_save_current".localized, systemImage: "arrow.down.circle")
            }
            .disabled(!options.isUsable)
            if manager.items.contains(where: { if case .failed = $0.state { return true }; return false }) {
                Button {
                    UnstreamDownloadManager.shared.retryFailed()
                } label: {
                    Label("unstream_retry_failed".localized, systemImage: "arrow.clockwise")
                }
            }
            if manager.pendingCount > 0 {
                Button {
                    UnstreamDownloadManager.shared.cancelAll()
                } label: {
                    Label("unstream_cancel_queue".localized, systemImage: "stop.circle")
                        .foregroundColor(.red)
                }
            }
        }
    }

    private var queueSection: some View {
        Section(header: HStack {
            Text("unstream_queue".localized)
            Spacer()
            Button("unstream_clear_list".localized) {
                UnstreamDownloadManager.shared.clearFinished()
            }
            .font(.footnote)
        }) {
            ForEach(manager.items.reversed()) { item in
                QueueRow(item: item)
            }
        }
    }

    private var librarySection: some View {
        Section(header: Text("unstream_library".localized),
                footer: Text("unstream_library_footer".localized)) {
            HStack {
                Text("unstream_saved_songs".localized)
                Spacer()
                Text("\(savedCount) · \(ByteCountFormatter.string(fromByteCount: savedBytes, countStyle: .file))")
                    .foregroundColor(.secondary)
            }
            if savedCount > 0 {
                Button {
                    confirmDestructive(title: "unstream_delete_all_title".localized,
                                       message: "unstream_delete_all_message".localized,
                                       confirm: "unstream_delete_all".localized) {
                        UnstreamDownloadManager.shared.deleteAllSaved()
                    }
                } label: {
                    Label("unstream_delete_all".localized, systemImage: "trash")
                        .foregroundColor(.red)
                }
            }
        }
    }

    // MARK: - Actions

    private func commitServer() {
        let trimmed = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Store the normalized form, so what is shown is what is used.
        let normalized = UnstreamAPI.normalizedBaseURL(trimmed)?.absoluteString ?? trimmed
        serverText = normalized
        if options.serverURL != normalized {
            options.serverURL = normalized
            connection = .unknown
        }
    }

    private func testConnection() {
        commitServer()
        guard let url = UnstreamAPI.normalizedBaseURL(serverText) else { return }
        connection = .checking
        UnstreamAPI(baseURL: url).health { result in
            DispatchQueue.main.async {
                switch result {
                case .success: connection = .ok
                case let .failure(error): connection = .failed(error.description)
                }
            }
        }
    }

    private func refreshLibraryStats() {
        let library = UnstreamLibrary.shared
        savedCount = library.allEntries.count
        savedBytes = library.totalBytes
    }
}

private struct QueueRow: View {
    let item: UnstreamQueueItem

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.song.title)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        let artist = item.song.artists.joined(separator: ", ")
        let status: String
        switch item.state {
        case .waiting: status = "unstream_state_waiting".localized
        case .starting: status = "unstream_state_starting".localized
        case let .serverWorking(stage, progress):
            let percent = Int((progress * 100).rounded())
            status = percent > 0 ? "\(stage) · \(percent)%" : stage
        case .transferring: status = "unstream_state_transferring".localized
        case .saved: status = "unstream_state_saved".localized
        case let .failed(reason): status = reason
        }
        return artist.isEmpty ? status : "\(artist) — \(status)"
    }

    @ViewBuilder
    private var icon: some View {
        switch item.state {
        case .waiting:
            Image(systemName: "clock").foregroundColor(.secondary)
        case .starting, .serverWorking, .transferring:
            ProgressView()
        case .saved:
            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
        }
    }
}

import AuthenticationServices
import Combine
import CryptoKit
import Foundation
import MediaPlayer
import MusicKit
import SwiftUI
import UIKit

enum DriveMediaSource: String, CaseIterable, Identifiable {
    case appleMusic = "appleMusic"
    case spotify = "spotify"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appleMusic: "Apple Music"
        case .spotify: "Spotify"
        }
    }

    var symbol: String {
        switch self {
        case .appleMusic: "music.note"
        case .spotify: "dot.radiowaves.left.and.right"
        }
    }
}

struct NowPlayingSnapshot: Equatable {
    let title: String
    let artist: String
    let isPlaying: Bool
    let artworkImage: UIImage?
    let source: DriveMediaSource
}

enum DriveMediaAvailability: Equatable {
    case ready
    case authorizationRequired
    case denied
    case empty
    case spotifySetupNeeded
}

private struct SpotifyTokenResponse: Decodable {
    let access_token: String
    let expires_in: Int
    let refresh_token: String?
}

private struct SpotifyCurrentlyPlayingResponse: Decodable {
    struct Item: Decodable {
        struct Artist: Decodable { let name: String }
        struct Album: Decodable {
            struct ImageItem: Decodable { let url: String }
            let images: [ImageItem]
        }
        let name: String
        let artists: [Artist]
        let album: Album
    }

    let is_playing: Bool
    let item: Item?
}

enum SpotifyPKCE {
    static func makeCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    static func makeCodeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URL(Data(digest))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

@MainActor
final class DriveMediaController: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published var source: DriveMediaSource {
        didSet {
            UserDefaults.standard.set(source.rawValue, forKey: Self.sourceStorageKey)
            if isMonitoring {
                restartMonitoringForCurrentSource()
            }
        }
    }

    @Published private(set) var availability: DriveMediaAvailability = .empty
    @Published private(set) var nowPlaying: NowPlayingSnapshot?
    @Published private(set) var spotifyStatusMessage: String?
    @Published var spotifyClientID: String {
        didSet {
            let trimmed = spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(trimmed, forKey: Self.spotifyClientIDKey)
        }
    }

    private static let sourceStorageKey = "speedometer.driveMode.mediaSource"
    private static let spotifyClientIDKey = "speedometer.spotify.clientID"
    private static let spotifyAccessTokenKey = "speedometer.spotify.accessToken"
    private static let spotifyRefreshTokenKey = "speedometer.spotify.refreshToken"
    private static let spotifyExpiryKey = "speedometer.spotify.tokenExpiry"
    static let spotifyRedirectURI = "velura://spotify-callback"

    private let systemPlayer = MPMusicPlayerController.systemMusicPlayer
    private var observers: [NSObjectProtocol] = []
    private var spotifyPollTask: Task<Void, Never>?
    private var spotifyManualRefreshTask: Task<Void, Never>?
    private var authSession: ASWebAuthenticationSession?
    private var isMonitoring = false
    private var cachedArtworkURL: String?
    private var cachedArtworkImage: UIImage?
    private var monitoringGeneration = RequestGeneration()
    private var spotifyRefreshGeneration = RequestGeneration()
    private var spotifyCommandGeneration = RequestGeneration()
    private var spotifyTokenWriteGeneration = RequestGeneration()
    private var credentialGeneration = RequestGeneration()
    private var authGeneration = RequestGeneration()
    private var tokenRefreshTask: Task<SpotifyTokenResult, Never>?
    private var tokenRefreshTaskCredentials: UInt64?
    private var tokenRefreshTaskID = UUID()

    private enum SpotifyTokenResult {
        case token(String, credentials: UInt64)
        case unavailable
        case superseded
    }

    var isSpotifyAppInstalled: Bool {
        guard let url = URL(string: "spotify://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    var isSpotifyConnected: Bool {
        SpotifyCredentialStore.isConnected
    }

    override init() {
        SpotifyCredentialStore.migrateLegacyTokensIfNeeded()
        let savedSource = UserDefaults.standard.string(forKey: Self.sourceStorageKey)
        self.source = DriveMediaSource(rawValue: savedSource ?? "") ?? .appleMusic
        let storedClientID = UserDefaults.standard.string(forKey: Self.spotifyClientIDKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.spotifyClientID = storedClientID.isEmpty ? Self.bundledClientID : storedClientID
        super.init()
    }

    /// Optional Client ID baked into a private build. Public builds ship without one, so
    /// every user supplies their own via the setup sheet.
    private static var bundledClientID: String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "SpotifyClientID") as? String else { return "" }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func startMonitoring() {
        guard !isMonitoring else {
            refreshState()
            return
        }
        isMonitoring = true
        restartMonitoringForCurrentSource()
    }

    func stopMonitoring() {
        isMonitoring = false
        monitoringGeneration.advance()
        spotifyRefreshGeneration.advance()
        spotifyCommandGeneration.advance()
        cancelSpotifyTokenRefresh()
        stopAppleMusicObservers()
        spotifyPollTask?.cancel()
        spotifyPollTask = nil
        spotifyManualRefreshTask?.cancel()
        spotifyManualRefreshTask = nil
    }

    deinit {
        spotifyPollTask?.cancel()
        spotifyManualRefreshTask?.cancel()
        tokenRefreshTask?.cancel()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func restartMonitoringForCurrentSource() {
        monitoringGeneration.advance()
        spotifyRefreshGeneration.advance()
        spotifyCommandGeneration.advance()
        cancelSpotifyTokenRefresh()
        stopAppleMusicObservers()
        spotifyPollTask?.cancel()
        spotifyPollTask = nil
        spotifyManualRefreshTask?.cancel()
        spotifyManualRefreshTask = nil
        nowPlaying = nil
        availability = .empty
        spotifyStatusMessage = nil

        switch source {
        case .appleMusic:
            startAppleMusicObservers()
            refreshAppleMusicState()
        case .spotify:
            startSpotifyPolling()
        }
    }

    private func startAppleMusicObservers() {
        systemPlayer.beginGeneratingPlaybackNotifications()
        let center = NotificationCenter.default
        let monitoring = monitoringGeneration.value
        let handleChange: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      self.isMonitoring,
                      self.source == .appleMusic,
                      self.monitoringGeneration.isCurrent(monitoring) else { return }
                self.refreshAppleMusicState()
            }
        }
        let playbackObserver = center.addObserver(
            forName: .MPMusicPlayerControllerPlaybackStateDidChange,
            object: systemPlayer,
            queue: .main,
            using: handleChange
        )
        let itemObserver = center.addObserver(
            forName: .MPMusicPlayerControllerNowPlayingItemDidChange,
            object: systemPlayer,
            queue: .main,
            using: handleChange
        )
        observers = [playbackObserver, itemObserver]
    }

    private func stopAppleMusicObservers() {
        guard !observers.isEmpty else { return }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        systemPlayer.endGeneratingPlaybackNotifications()
    }

    func refreshState() {
        switch source {
        case .appleMusic:
            refreshAppleMusicState()
        case .spotify:
            spotifyManualRefreshTask?.cancel()
            let monitoring = monitoringGeneration.value
            spotifyManualRefreshTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                await self?.refreshSpotifyNowPlaying(monitoringGeneration: monitoring)
            }
        }
    }

    // MARK: - Apple Music

    func requestAppleMusicAuthorization() {
        let monitoring = monitoringGeneration.value
        Task { @MainActor [weak self] in
            _ = await MusicAuthorization.request()
            guard let self,
                  self.isMonitoring,
                  self.source == .appleMusic,
                  self.monitoringGeneration.isCurrent(monitoring) else { return }
            self.refreshAppleMusicState()
        }
    }

    private func refreshAppleMusicState() {
        guard source == .appleMusic else { return }
        let status = MusicAuthorization.currentStatus
        switch status {
        case .notDetermined:
            availability = .authorizationRequired
            nowPlaying = nil
        case .denied, .restricted:
            availability = .denied
            nowPlaying = nil
        case .authorized:
            guard let item = systemPlayer.nowPlayingItem else {
                availability = .empty
                nowPlaying = nil
                return
            }
            let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = item.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
            let artwork = item.artwork?.image(at: CGSize(width: 96, height: 96))
            let isPlaying = systemPlayer.playbackState == .playing
            nowPlaying = NowPlayingSnapshot(
                title: (title?.isEmpty == false ? title! : "Unknown Track"),
                artist: (artist?.isEmpty == false ? artist! : "Apple Music"),
                isPlaying: isPlaying,
                artworkImage: artwork,
                source: .appleMusic
            )
            availability = .ready
        @unknown default:
            availability = .empty
            nowPlaying = nil
        }
    }

    // MARK: - Spotify PKCE + Web API

    func connectSpotify() {
        let clientID = spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else {
            availability = .spotifySetupNeeded
            spotifyStatusMessage = "Add your own Spotify Client ID to enable live controls."
            return
        }

        let verifier = SpotifyPKCE.makeCodeVerifier()
        let challenge = SpotifyPKCE.makeCodeChallenge(for: verifier)
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.spotifyRedirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "scope", value: "user-read-currently-playing user-read-playback-state user-modify-playback-state")
        ]
        guard let authURL = components?.url else { return }

        authSession?.cancel()
        authSession = nil
        cancelSpotifyTokenRefresh()
        let generation = authGeneration.advance()

        let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: "velura") { [weak self] callbackURL, error in
            Task { @MainActor [weak self] in
                guard let self, self.authGeneration.isCurrent(generation) else { return }
                self.authSession = nil
                if let error {
                    self.spotifyStatusMessage = error.localizedDescription
                    return
                }
                guard let callbackURL,
                      let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems,
                      let code = items.first(where: { $0.name == "code" })?.value else {
                    self.spotifyStatusMessage = "Spotify authorization was cancelled."
                    return
                }
                await self.exchangeSpotifyCode(
                    code,
                    verifier: verifier,
                    clientID: clientID,
                    authGeneration: generation
                )
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        session.start()
    }

    func disconnectSpotify() {
        authGeneration.advance()
        authSession?.cancel()
        authSession = nil
        spotifyRefreshGeneration.advance()
        spotifyCommandGeneration.advance()
        credentialGeneration.advance()
        cancelSpotifyTokenRefresh()
        SpotifyCredentialStore.clear()
        cachedArtworkURL = nil
        cachedArtworkImage = nil
        nowPlaying = nil
        availability = .spotifySetupNeeded
        spotifyStatusMessage = nil
        spotifyPollTask?.cancel()
        spotifyPollTask = nil
        spotifyManualRefreshTask?.cancel()
        spotifyManualRefreshTask = nil
    }

    func openSpotifyApp() {
        if let appURL = URL(string: "spotify://"), UIApplication.shared.canOpenURL(appURL) {
            UIApplication.shared.open(appURL)
        } else if let webURL = URL(string: "https://open.spotify.com") {
            UIApplication.shared.open(webURL)
        }
    }

    private func exchangeSpotifyCode(
        _ code: String,
        verifier: String,
        clientID: String,
        authGeneration generation: UInt64
    ) async {
        guard let url = URL(string: "https://accounts.spotify.com/api/token") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var bodyComponents = URLComponents()
        bodyComponents.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: Self.spotifyRedirectURI),
            URLQueryItem(name: "code_verifier", value: verifier)
        ]
        request.httpBody = bodyComponents.percentEncodedQuery?.data(using: .utf8)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled, authGeneration.isCurrent(generation) else { return }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                spotifyStatusMessage = "Spotify token exchange failed. Check Client ID and Redirect URI."
                return
            }
            let decoded = try JSONDecoder().decode(SpotifyTokenResponse.self, from: data)
            storeSpotifyTokens(decoded)
            credentialGeneration.advance()
            spotifyStatusMessage = nil
            if isMonitoring && source == .spotify {
                startSpotifyPolling()
            } else {
                await refreshSpotifyNowPlaying()
            }
        } catch {
            guard !Task.isCancelled, authGeneration.isCurrent(generation) else { return }
            spotifyStatusMessage = "Could not connect to Spotify."
        }
    }

    private func cancelSpotifyTokenRefresh() {
        tokenRefreshTask?.cancel()
        tokenRefreshTask = nil
        tokenRefreshTaskCredentials = nil
        tokenRefreshTaskID = UUID()
        spotifyTokenWriteGeneration.advance()
    }

    private func refreshSpotifyTokenIfNeeded(
        expectedCredentialGeneration credentials: UInt64
    ) async -> SpotifyTokenResult {
        guard !Task.isCancelled, credentialGeneration.isCurrent(credentials) else {
            return .superseded
        }
        let currentToken = SpotifyCredentialStore.accessToken
        let expiry = SpotifyCredentialStore.expiry
        if let currentToken, !currentToken.isEmpty, Date().timeIntervalSince1970 < expiry - 60 {
            return .token(currentToken, credentials: credentials)
        }

        if let tokenRefreshTask, tokenRefreshTaskCredentials == credentials {
            let result = await tokenRefreshTask.value
            guard !Task.isCancelled else { return .superseded }
            return result
        }

        let taskID = UUID()
        tokenRefreshTaskID = taskID
        tokenRefreshTaskCredentials = credentials
        let task = Task { [weak self] in
            guard let self else { return SpotifyTokenResult.superseded }
            let result = await self.performSpotifyTokenRefresh(expectedCredentials: credentials)
            if self.tokenRefreshTaskID == taskID {
                self.tokenRefreshTask = nil
                self.tokenRefreshTaskCredentials = nil
            }
            return result
        }
        tokenRefreshTask = task
        let result = await task.value
        guard !Task.isCancelled else { return .superseded }
        return result
    }

    private func performSpotifyTokenRefresh(
        expectedCredentials credentials: UInt64
    ) async -> SpotifyTokenResult {
        guard !Task.isCancelled, credentialGeneration.isCurrent(credentials) else {
            return .superseded
        }
        let clientID = spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty,
              let refreshToken = SpotifyCredentialStore.refreshToken,
              !refreshToken.isEmpty,
              let url = URL(string: "https://accounts.spotify.com/api/token") else {
            if let currentToken = SpotifyCredentialStore.accessToken {
                return .token(currentToken, credentials: credentials)
            }
            return .unavailable
        }

        let writeGeneration = spotifyTokenWriteGeneration.advance()
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var bodyComponents = URLComponents()
        bodyComponents.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken)
        ]
        request.httpBody = bodyComponents.percentEncodedQuery?.data(using: .utf8)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled,
                  spotifyTokenWriteGeneration.isCurrent(writeGeneration),
                  credentialGeneration.isCurrent(credentials) else { return .superseded }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return .unavailable
            }
            let decoded = try JSONDecoder().decode(SpotifyTokenResponse.self, from: data)
            guard !Task.isCancelled,
                  spotifyTokenWriteGeneration.isCurrent(writeGeneration),
                  credentialGeneration.isCurrent(credentials) else { return .superseded }
            storeSpotifyTokens(decoded)
            return .token(decoded.access_token, credentials: credentials)
        } catch {
            if Task.isCancelled
                || !spotifyTokenWriteGeneration.isCurrent(writeGeneration)
                || !credentialGeneration.isCurrent(credentials) {
                return .superseded
            }
            return .unavailable
        }
    }

    private func storeSpotifyTokens(_ token: SpotifyTokenResponse) {
        SpotifyCredentialStore.store(
            accessToken: token.access_token,
            refreshToken: token.refresh_token,
            expiresIn: Double(token.expires_in)
        )
    }

    private func startSpotifyPolling() {
        spotifyPollTask?.cancel()
        spotifyPollTask = nil
        guard isMonitoring, source == .spotify else { return }
        let monitoring = monitoringGeneration.value
        spotifyPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self,
                      self.monitoringGeneration.isCurrent(monitoring),
                      self.isMonitoring,
                      self.source == .spotify else { return }
                await self.refreshSpotifyNowPlaying(monitoringGeneration: monitoring)
                guard !Task.isCancelled,
                      self.monitoringGeneration.isCurrent(monitoring),
                      self.isMonitoring,
                      self.source == .spotify,
                      self.isSpotifyConnected else { return }
                do {
                    try await Task.sleep(nanoseconds: 4_000_000_000)
                } catch {
                    return
                }
            }
        }
    }

    private func canApplySpotifyUpdate(
        monitoring: UInt64,
        refresh: UInt64? = nil,
        credentials: UInt64? = nil,
        command: UInt64? = nil
    ) -> Bool {
        guard !Task.isCancelled,
              source == .spotify,
              monitoringGeneration.isCurrent(monitoring) else { return false }
        if let refresh, !spotifyRefreshGeneration.isCurrent(refresh) { return false }
        if let credentials, !credentialGeneration.isCurrent(credentials) { return false }
        if let command, !spotifyCommandGeneration.isCurrent(command) { return false }
        return true
    }

    private func refreshSpotifyNowPlaying(monitoringGeneration expectedMonitoring: UInt64? = nil) async {
        let monitoring = expectedMonitoring ?? monitoringGeneration.value
        guard canApplySpotifyUpdate(monitoring: monitoring) else { return }
        guard isSpotifyConnected else {
            guard canApplySpotifyUpdate(monitoring: monitoring) else { return }
            nowPlaying = nil
            availability = .spotifySetupNeeded
            return
        }

        let refresh = spotifyRefreshGeneration.advance()
        var credentials = credentialGeneration.value
        let tokenResult = await refreshSpotifyTokenIfNeeded(
            expectedCredentialGeneration: credentials
        )
        let token: String
        switch tokenResult {
        case .superseded:
            return
        case .unavailable:
            guard canApplySpotifyUpdate(
                monitoring: monitoring,
                refresh: refresh,
                credentials: credentials
            ) else { return }
            nowPlaying = nil
            availability = .spotifySetupNeeded
            return
        case .token(let accessToken, let updatedCredentials):
            token = accessToken
            credentials = updatedCredentials
        }
        guard let url = URL(string: "https://api.spotify.com/v1/me/player/currently-playing") else {
            return
        }
        guard canApplySpotifyUpdate(monitoring: monitoring, refresh: refresh, credentials: credentials) else { return }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard canApplySpotifyUpdate(monitoring: monitoring, refresh: refresh, credentials: credentials) else { return }
            guard let http = response as? HTTPURLResponse else { return }
            if http.statusCode == 204 {
                nowPlaying = nil
                availability = .empty
                return
            }
            if http.statusCode == 401 {
                // A silent logout mid-drive looked like a bug. Clear the tokens,
                // but say why and stop polling until the user reconnects.
                SpotifyCredentialStore.clear()
                credentialGeneration.advance()
                nowPlaying = nil
                availability = .spotifySetupNeeded
                spotifyStatusMessage = "Spotify session expired. Reconnect to continue."
                spotifyPollTask?.cancel()
                spotifyPollTask = nil
                return
            }
            guard (200...299).contains(http.statusCode) else { return }
            let payload = try JSONDecoder().decode(SpotifyCurrentlyPlayingResponse.self, from: data)
            guard let item = payload.item else {
                nowPlaying = nil
                availability = .empty
                return
            }

            let artist = item.artists.map(\.name).joined(separator: ", ")
            let artworkURL = item.album.images.last?.url ?? item.album.images.first?.url
            let artwork = await loadArtwork(
                urlString: artworkURL,
                monitoring: monitoring,
                refresh: refresh,
                credentials: credentials
            )
            guard canApplySpotifyUpdate(monitoring: monitoring, refresh: refresh, credentials: credentials) else { return }
            nowPlaying = NowPlayingSnapshot(
                title: item.name,
                artist: artist.isEmpty ? "Spotify" : artist,
                isPlaying: payload.is_playing,
                artworkImage: artwork,
                source: .spotify
            )
            availability = .ready
        } catch {
            // Keep last valid snapshot on transient network hiccups.
        }
    }

    private func loadArtwork(
        urlString: String?,
        monitoring: UInt64,
        refresh: UInt64,
        credentials: UInt64
    ) async -> UIImage? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        if cachedArtworkURL == urlString, let cachedArtworkImage {
            return cachedArtworkImage
        }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard canApplySpotifyUpdate(
                monitoring: monitoring,
                refresh: refresh,
                credentials: credentials
            ) else { return nil }
            if let image = UIImage(data: data) {
                cachedArtworkURL = urlString
                cachedArtworkImage = image
                return image
            }
        } catch { }
        return nil
    }

    private func sendSpotifyPlayerCommand(method: String, path: String) {
        let monitoring = monitoringGeneration.value
        let credentials = credentialGeneration.value
        let command = spotifyCommandGeneration.advance()
        Task { [weak self] in
            guard let self,
                  self.canApplySpotifyUpdate(
                      monitoring: monitoring,
                      credentials: credentials,
                      command: command
                  ) else { return }
            let tokenResult = await self.refreshSpotifyTokenIfNeeded(
                expectedCredentialGeneration: credentials
            )
            let token: String
            let updatedCredentials: UInt64
            switch tokenResult {
            case .superseded, .unavailable:
                return
            case .token(let accessToken, let resultCredentials):
                token = accessToken
                updatedCredentials = resultCredentials
            }
            guard self.canApplySpotifyUpdate(
                monitoring: monitoring,
                credentials: updatedCredentials,
                command: command
            ),
            let url = URL(string: "https://api.spotify.com/v1/me/player/\(path)") else { return }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                guard self.canApplySpotifyUpdate(
                    monitoring: monitoring,
                    credentials: updatedCredentials,
                    command: command
                ) else { return }
                if let http = response as? HTTPURLResponse, http.statusCode == 403 {
                    self.spotifyStatusMessage = "Spotify Premium is required for remote playback control."
                } else {
                    self.spotifyStatusMessage = nil
                }
            } catch {
                return
            }
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
            } catch {
                return
            }
            guard self.canApplySpotifyUpdate(
                monitoring: monitoring,
                credentials: updatedCredentials,
                command: command
            ) else { return }
            await self.refreshSpotifyNowPlaying(monitoringGeneration: monitoring)
        }
    }

    // MARK: - Playback Controls

    func togglePlayPause() {
        switch source {
        case .appleMusic:
            guard availability == .ready else { return }
            if systemPlayer.playbackState == .playing {
                systemPlayer.pause()
            } else {
                systemPlayer.play()
            }
            refreshAppleMusicState()
        case .spotify:
            guard availability == .ready else { return }
            let playing = nowPlaying?.isPlaying == true
            sendSpotifyPlayerCommand(method: "PUT", path: playing ? "pause" : "play")
        }
    }

    func skipToNext() {
        switch source {
        case .appleMusic:
            guard availability == .ready else { return }
            systemPlayer.skipToNextItem()
            refreshAppleMusicState()
        case .spotify:
            guard availability == .ready else { return }
            sendSpotifyPlayerCommand(method: "POST", path: "next")
        }
    }

    func skipToPrevious() {
        switch source {
        case .appleMusic:
            guard availability == .ready else { return }
            systemPlayer.skipToPreviousItem()
            refreshAppleMusicState()
        case .spotify:
            guard availability == .ready else { return }
            sendSpotifyPlayerCommand(method: "POST", path: "previous")
        }
    }

    // MARK: - ASWebAuthenticationPresentationContextProviding

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
                ?? ASPresentationAnchor()
        }
    }
}

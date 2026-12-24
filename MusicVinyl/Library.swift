import Foundation
import UIKit

/// ライブラリの1枚（アルバムまたはプレイリスト）
struct LibraryItem: Identifiable, Equatable, Hashable {
    enum Kind: String { case album, playlist }
    var id: String
    var kind: Kind
    var name: String
    var subtitle: String // アーティスト名 / 作成者
    var imageURL: URL?
    var addedAt: Date?
    var totalTracks: Int
    var releaseYear: String? = nil

    var uri: String { "spotify:\(kind.rawValue):\(id)" }
}

/// 詳細画面の1曲
struct TrackRow: Identifiable, Equatable {
    var id: String
    var name: String
    var artist: String
    var durationMs: Int
    var index: Int // コンテキスト内の位置（再生開始用）
}

/// キューの1曲
struct QueueRow: Identifiable, Equatable {
    var id: String
    var name: String
    var artist: String
}

extension SpotifyClient {
    /// 認証つきAPIリクエスト。戻り値は (データ, ステータスコード)
    func api(_ path: String) async -> (Data, Int)? {
        guard isConnected, let token = await validAccessToken(),
              let url = URL(string: "https://api.spotify.com/v1" + path) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return (data, http.statusCode)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(type, from: data)
    }

    // MARK: - ライブラリ

    /// 保存済みアルバム。403なら再接続が必要（スコープ追加のため）
    func fetchSavedAlbums() async -> (items: [LibraryItem], needsReconnect: Bool) {
        var items: [LibraryItem] = []
        var offset = 0
        while offset < 300 {
            guard let (data, code) = await api("/me/albums?limit=50&offset=\(offset)") else { break }
            if code == 403 { return (items, true) }
            guard code == 200, let page = decode(SavedAlbumsPage.self, from: data) else { break }
            items += page.items.map { entry in
                LibraryItem(
                    id: entry.album.id,
                    kind: .album,
                    name: entry.album.name,
                    subtitle: entry.album.artists?.map(\.name).joined(separator: ", ") ?? "",
                    imageURL: entry.album.images?.first?.url.flatMap { URL(string: $0) },
                    addedAt: Self.parseDate(entry.addedAt),
                    totalTracks: entry.album.totalTracks ?? 0,
                    releaseYear: entry.album.releaseDate.map { String($0.prefix(4)) }
                )
            }
            if page.next == nil || page.items.isEmpty { break }
            offset += 50
        }
        return (items, false)
    }

    func fetchPlaylists() async -> (items: [LibraryItem], needsReconnect: Bool) {
        var items: [LibraryItem] = []
        var offset = 0
        while offset < 300 {
            guard let (data, code) = await api("/me/playlists?limit=50&offset=\(offset)") else { break }
            if code == 403 { return (items, true) }
            guard code == 200, let page = decode(PlaylistsPage.self, from: data) else {
                if items.isEmpty { status = "プレイリスト取得エラー (\(code))" }
                break
            }
            items += page.items.compactMap { pl in
                guard let id = pl.id else { return nil }
                return LibraryItem(
                    id: id,
                    kind: .playlist,
                    name: pl.name ?? "",
                    subtitle: pl.owner?.displayName ?? "",
                    imageURL: pl.images?.first?.url.flatMap { URL(string: $0) },
                    addedAt: nil,
                    totalTracks: pl.totalTracks
                )
            }
            if page.next == nil || page.items.isEmpty { break }
            offset += 50
        }
        return (items, false)
    }

    /// アルバム1枚の情報（再生中アルバムへ移動用）
    func fetchAlbumItem(id: String) async -> LibraryItem? {
        guard let (data, code) = await api("/albums/\(id)"), code == 200,
              let album = decode(AlbumObject.self, from: data) else { return nil }
        return LibraryItem(
            id: album.id, kind: .album, name: album.name,
            subtitle: album.artists?.map(\.name).joined(separator: ", ") ?? "",
            imageURL: album.images?.first?.url.flatMap { URL(string: $0) },
            addedAt: nil, totalTracks: album.totalTracks ?? 0,
            releaseYear: album.releaseDate.map { String($0.prefix(4)) }
        )
    }

    // MARK: - 詳細（曲リスト）

    func fetchTracks(of item: LibraryItem) async -> [TrackRow] {
        switch item.kind {
        case .album:
            var rows: [TrackRow] = []
            var offset = 0
            while offset < 300 {
                guard let (data, code) = await api("/albums/\(item.id)/tracks?limit=50&offset=\(offset)"),
                      code == 200, let page = decode(AlbumTracksPage.self, from: data) else { break }
                rows += page.items.enumerated().map { i, t in
                    TrackRow(id: t.id ?? "\(offset + i)", name: t.name,
                             artist: t.artists?.map(\.name).joined(separator: ", ") ?? item.subtitle,
                             durationMs: t.durationMs, index: offset + i)
                }
                if page.next == nil || page.items.isEmpty { break }
                offset += 50
            }
            return rows
        case .playlist:
            var rows: [TrackRow] = []
            var offset = 0
            while offset < 500 {
                guard let (data, code) = await api("/playlists/\(item.id)/items?limit=100&offset=\(offset)&fields=next,items(item(id,name,duration_ms,artists(name)))") else { break }
                guard code == 200, let page = decode(PlaylistTracksPage.self, from: data) else {
                    if rows.isEmpty { status = "プレイリスト取得エラー (\(code))" }
                    break
                }
                rows += page.items.enumerated().compactMap { i, entry in
                    guard let t = entry.item, let id = t.id else { return nil }
                    return TrackRow(id: id, name: t.name,
                                    artist: t.artists?.map(\.name).joined(separator: ", ") ?? "",
                                    durationMs: t.durationMs, index: offset + i)
                }
                if page.next == nil || page.items.isEmpty { break }
                offset += 100
            }
            return rows
        }
    }

    /// 曲リストのお気に入り状態（最大50曲ずつ）
    func fetchLikedFlags(trackIDs: [String]) async -> [String: Bool] {
        var result: [String: Bool] = [:]
        var start = 0
        while start < trackIDs.count {
            let chunk = Array(trackIDs[start..<min(start + 50, trackIDs.count)])
            let ids = chunk.joined(separator: ",")
            if let (data, code) = await api("/me/tracks/contains?ids=\(ids)"), code == 200,
               let flags = try? JSONDecoder().decode([Bool].self, from: data) {
                for (id, flag) in zip(chunk, flags) { result[id] = flag }
            }
            start += 50
        }
        return result
    }

    @discardableResult
    func retryPendingPlay() async -> Bool {
        guard let pending = pendingPlay else { return false }
        pendingPlay = nil
        // Spotifyがデバイスとして見えるまで少し待って再試行
        for _ in 0..<5 {
            try? await Task.sleep(nanoseconds: 800_000_000)
            if let (devData, code) = await api("/me/player/devices"), code == 200,
               let json = try? JSONSerialization.jsonObject(with: devData) as? [String: Any],
               let devices = json["devices"] as? [[String: Any]], !devices.isEmpty {
                return await playContext(pending.item, offset: pending.offset, allowWake: false)
            }
        }
        status = "再生デバイスが見つかりません（Spotifyで一度再生してください）"
        return false
    }

    // MARK: - 再生開始

    /// アルバム/プレイリストを、指定位置の曲から再生する
    /// まずAPIで再生を試み、「再生デバイスが見つかりません」(404)の時だけ
    /// Spotifyアプリを開いて起こし、戻ってきたら自動で再試行する
    /// 戻り値は再生開始に成功したか（デバイスなしでSpotifyを開いた場合はfalse）
    @discardableResult
    func playContext(_ item: LibraryItem, offset: Int, allowWake: Bool = true) async -> Bool {
        let body: [String: Any] = [
            "context_uri": item.uri,
            "offset": ["position": offset],
            "position_ms": 0
        ]
        let data = try? JSONSerialization.data(withJSONObject: body)
        // デバイスが見えていれば指定する。見えなくても、別曲が再生中なら
        // アクティブなデバイスでそのまま切り替えられることがあるため、
        // 先に開くのではなく、まずAPIで試す
        var path = "/me/player/play"
        if let (devData, code) = await api("/me/player/devices"), code == 200,
           let json = try? JSONSerialization.jsonObject(with: devData) as? [String: Any],
           let devices = json["devices"] as? [[String: Any]], !devices.isEmpty {
            let device = devices.first(where: { ($0["is_active"] as? Bool) == true }) ?? devices[0]
            if let deviceId = device["id"] as? String {
                path += "?device_id=\(deviceId)"
            }
        }
        let result = await playerCommand(method: "PUT", path: path, body: data)
        if result == 404 && allowWake {
            // デバイスが見つからない時だけ、そのアルバムでSpotifyを開いて起こす
            pendingPlay = (item, offset)
            status = "Spotifyを開きます。戻ると再生が始まります"
            if let url = URL(string: item.uri) {
                await MainActor.run { UIApplication.shared.open(url) }
            }
            return false
        }
        return [200, 202, 204].contains(result)
    }

    // MARK: - キュー

    func fetchQueue() async -> [QueueRow] {
        guard let (data, code) = await api("/me/player/queue"), code == 200,
              let queue = decode(QueueFull.self, from: data) else { return [] }
        var rows: [QueueRow] = []
        if let current = queue.currentlyPlaying, let id = current.id {
            rows.append(QueueRow(id: "current-\(id)", name: current.name ?? "",
                                 artist: current.artists?.map(\.name).joined(separator: ", ") ?? ""))
        }
        rows += queue.queue.enumerated().compactMap { i, t in
            guard let id = t.id else { return nil }
            return QueueRow(id: id + "-\(i)", name: t.name ?? "",
                            artist: t.artists?.map(\.name).joined(separator: ", ") ?? "")
        }
        return rows
    }

    // MARK: - 検索

    func searchLibrary(query: String) async -> [LibraryItem] {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        guard let (data, code) = await api("/search?q=\(q)&type=album,playlist&limit=10"),
              code == 200, let result = decode(SearchResult.self, from: data) else { return [] }
        var items: [LibraryItem] = []
        items += (result.albums?.items ?? []).map { album in
            LibraryItem(id: album.id, kind: .album, name: album.name,
                        subtitle: album.artists?.map(\.name).joined(separator: ", ") ?? "",
                        imageURL: album.images?.first?.url.flatMap { URL(string: $0) },
                        addedAt: nil, totalTracks: album.totalTracks ?? 0,
                        releaseYear: album.releaseDate.map { String($0.prefix(4)) })
        }
        items += (result.playlists?.items ?? []).compactMap { pl in
            guard let id = pl.id else { return nil }
            return LibraryItem(id: id, kind: .playlist, name: pl.name ?? "",
                               subtitle: pl.owner?.displayName ?? "",
                               imageURL: pl.images?.first?.url.flatMap { URL(string: $0) },
                               addedAt: nil, totalTracks: pl.totalTracks)
        }
        return items
    }

    private static func parseDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = ISO8601DateFormatter()
        return formatter.date(from: text)
    }
}

// MARK: - レスポンス型

private struct ImageObject: Decodable { let url: String? }
private struct ArtistObject: Decodable { let name: String }

private struct AlbumObject: Decodable {
    let id: String
    let name: String
    let artists: [ArtistObject]?
    let images: [ImageObject]?
    let totalTracks: Int?
    let releaseDate: String?
}

private struct SavedAlbumsPage: Decodable {
    let items: [Entry]
    let next: String?
    struct Entry: Decodable {
        let addedAt: String?
        let album: AlbumObject
    }
}

private struct PlaylistObject: Decodable {
    let id: String?
    let name: String?
    let images: [ImageObject]?
    let owner: Owner?
    // 2026年2月のAPI変更で tracks は items に改名され、旧tracksはnullになる
    let tracks: Summary?
    let items: Summary?
    struct Owner: Decodable { let displayName: String? }
    struct Summary: Decodable { let total: Int? }
    var totalTracks: Int { items?.total ?? tracks?.total ?? 0 }
}

private struct PlaylistsPage: Decodable {
    let items: [PlaylistObject]
    let next: String?
}

private struct AlbumTracksPage: Decodable {
    let items: [Track]
    let next: String?
    struct Track: Decodable {
        let id: String?
        let name: String
        let durationMs: Int
        let artists: [ArtistObject]?
    }
}

private struct PlaylistTracksPage: Decodable {
    let items: [Entry]
    let next: String?
    struct Entry: Decodable {
        let item: Track?
        private enum CodingKeys: String, CodingKey { case item, track }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // 新仕様は item。旧仕様の track（オブジェクト）も読む。
            // 新仕様では track がBoolになることがあるので、失敗したら無視する
            item = (try? container.decodeIfPresent(Track.self, forKey: .item)) ??
                   (try? container.decodeIfPresent(Track.self, forKey: .track)) ?? nil
        }
    }
    struct Track: Decodable {
        let id: String?
        let name: String
        let durationMs: Int
        let artists: [ArtistObject]?
    }
}

private struct QueueFull: Decodable {
    let currentlyPlaying: Track?
    let queue: [Track]
    struct Track: Decodable {
        let id: String?
        let name: String?
        let artists: [ArtistObject]?
    }
}

private struct SearchResult: Decodable {
    let albums: Albums?
    let playlists: Playlists?
    struct Albums: Decodable { let items: [AlbumObject] }
    struct Playlists: Decodable { let items: [PlaylistObject] }
}

import SwiftUI

/// ライブラリ画面。ジャケット全面のグリッドと、背表紙が並ぶ棚（リスト）の2表示。
/// 上部に アルバム/リスト 切替、並び替え、検索。
struct LibraryView: View {
    @ObservedObject var spotify: SpotifyClient
    var onSelect: (LibraryItem) -> Void
    var onOpenSettings: () -> Void

    enum Tab: String, CaseIterable { case albums = "アルバム", playlists = "リスト" }
    enum ViewMode: String, CaseIterable { case shelf = "リスト", grid = "グリッド" }
    enum Sort: String, CaseIterable {
        case recent = "最近の項目"
        case added = "最近追加されたもの"
        case name = "レコード名"
        case artist = "アーティスト名"
    }

    @State private var tab: Tab = .albums
    @AppStorage("libraryViewMode") private var viewModeRaw = ViewMode.grid.rawValue
    @AppStorage("librarySort") private var sortRaw = Sort.recent.rawValue
    @State private var albums: [LibraryItem] = []
    @State private var playlists: [LibraryItem] = []
    @State private var loading = false
    @State private var needsReconnect = false
    @State private var loadedOnce = false

    @State private var searching = false
    @State private var query = ""
    @State private var searchResults: [LibraryItem] = []
    @State private var searchTask: Task<Void, Never>?

    private var viewMode: ViewMode { ViewMode(rawValue: viewModeRaw) ?? .grid }
    private var sort: Sort { Sort(rawValue: sortRaw) ?? .recent }

    private var items: [LibraryItem] {
        let base = tab == .albums ? albums : playlists
        switch sort {
        case .recent:
            return base
        case .added:
            return base.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
        case .name:
            return base.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .artist:
            return base.sorted {
                let c = $0.subtitle.localizedStandardCompare($1.subtitle)
                if c != .orderedSame { return c == .orderedAscending }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    var body: some View {
        ZStack {
            // 深い赤の背景（棚の壁）
            RadialGradient(
                colors: [Color(red: 0.48, green: 0.10, blue: 0.05),
                         Color(red: 0.20, green: 0.03, blue: 0.02)],
                center: .center, startRadius: 60, endRadius: 620
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                if searching {
                    searchField
                }
                content
            }
        }
        .task {
            if !loadedOnce {
                loadedOnce = true
                await reload()
            }
        }
    }

    // MARK: - 上部バー

    private var topBar: some View {
        HStack {
            Menu {
                Picker("表示", selection: $viewModeRaw) {
                    ForEach(ViewMode.allCases, id: \.rawValue) { mode in
                        Label(mode.rawValue, systemImage: mode == .grid ? "square.grid.2x2" : "books.vertical")
                            .tag(mode.rawValue)
                    }
                }
                Divider()
                Picker("並び替え", selection: $sortRaw) {
                    ForEach(Sort.allCases, id: \.rawValue) { s in
                        Text(s.rawValue).tag(s.rawValue)
                    }
                }
            } label: {
                Image(systemName: viewMode == .grid ? "square.grid.2x2" : "books.vertical")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
            }

            Spacer()

            // アルバム / リスト
            HStack(spacing: 2) {
                ForEach(Tab.allCases, id: \.rawValue) { t in
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { tab = t }
                    } label: {
                        Text(t.rawValue)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(tab == t ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background(tab == t ? Color.white : Color.clear, in: Capsule())
                    }
                }
            }
            .padding(3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    searching.toggle()
                    if !searching { query = ""; searchResults = [] }
                }
            } label: {
                Image(systemName: searching ? "xmark" : "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.white.opacity(0.6))
            TextField("アルバム・プレイリストを検索", text: $query)
                .foregroundStyle(.white)
                .autocorrectionDisabled()
                .onChange(of: query) { _, newValue in
                    searchTask?.cancel()
                    let q = newValue.trimmingCharacters(in: .whitespaces)
                    guard q.count >= 2 else { searchResults = []; return }
                    searchTask = Task {
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        guard !Task.isCancelled else { return }
                        let results = await spotify.searchLibrary(query: q)
                        guard !Task.isCancelled else { return }
                        searchResults = results
                    }
                }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    // MARK: - 中身

    @ViewBuilder
    private var content: some View {
        if !spotify.isConnected {
            messageView(
                title: "Spotify未接続",
                body: "設定からMusicRainと同じClient IDで接続すると、保存済みアルバムとプレイリストがここに並びます。",
                buttonTitle: "設定を開く"
            ) { onOpenSettings() }
        } else if needsReconnect {
            messageView(
                title: "再接続が必要です",
                body: "ライブラリの読み取り権限が追加されました。もう一度接続し直すと表示できます。",
                buttonTitle: "Spotifyに再接続"
            ) { spotify.connect() }
        } else if loading && albums.isEmpty && playlists.isEmpty {
            Spacer()
            ProgressView().tint(.white)
            Spacer()
        } else if searching {
            if searchResults.isEmpty {
                messageView(title: query.count < 2 ? "検索" : "見つかりません",
                            body: "アルバム名やプレイリスト名で探せます。",
                            buttonTitle: nil, action: nil)
            } else {
                grid(searchResults)
            }
        } else if items.isEmpty {
            messageView(title: tab == .albums ? "保存済みアルバムがありません" : "プレイリストがありません",
                        body: "Spotifyで保存するとここに並びます。",
                        buttonTitle: "再読み込み") { Task { await reload() } }
        } else if viewMode == .grid {
            grid(items)
        } else {
            shelf(items)
        }
    }

    private func messageView(title: String, body: String, buttonTitle: String?, action: (() -> Void)?) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
            Text(body)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            if let buttonTitle, let action {
                Button(buttonTitle, action: action)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(.white, in: Capsule())
                    .padding(.top, 6)
            }
            Spacer()
        }
    }

    // MARK: - グリッド（ジャケット全面）

    private func grid(_ list: [LibraryItem]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 2)], spacing: 2) {
                ForEach(list) { item in
                    jacketImage(item)
                        .aspectRatio(1, contentMode: .fit)
                        .contentShape(Rectangle())
                        .onTapGesture { onSelect(item) }
                }
            }
            .padding(.bottom, 96) // ミニプレイヤー分
        }
        .refreshable { await reload() }
    }

    // MARK: - 棚（ジャケットの縦積み）

    private func shelf(_ list: [LibraryItem]) -> some View {
        GeometryReader { geo in
            // 広い画面（iPad・横向き）は背表紙の横並び、
            // スマホ縦画面はジャケットの縦積み
            if geo.size.width >= 700 || geo.size.width > geo.size.height * 1.15 {
                shelfHorizontal(list, geo: geo)
            } else {
                shelfVertical(list, geo: geo)
            }
        }
    }

    private func shelfVertical(_ list: [LibraryItem], geo: GeometryProxy) -> some View {
        let width = min(geo.size.width * 0.88, 560)
        return ScrollView(showsIndicators: false) {
                LazyVStack(spacing: -width * 0.30) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                        shelfItem(item, width: width)
                            .zIndex(Double(index))
                            .onTapGesture { onSelect(item) }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, width * 0.30)
                .padding(.bottom, 130)
            }
            .refreshable { await reload() }
    }

    private func shelfItem(_ item: LibraryItem, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            jacketImage(item)
                .frame(width: width, height: width)
                .overlay(
                    LinearGradient(colors: [.white.opacity(0.14), .clear, .black.opacity(0.30)],
                                   startPoint: .top, endPoint: .bottom)
                )
                .rotation3DEffect(.degrees(57), axis: (x: 1, y: 0, z: 0), perspective: 0.42)
                .frame(height: width * 0.54)
            // 背表紙（手前の縁）
            HStack(spacing: 6) {
                Text(item.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(.system(size: 11))
                    .opacity(0.75)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(width: width, height: 22)
            .background(
                LinearGradient(colors: [Color(white: 0.16), Color(white: 0.07)],
                               startPoint: .top, endPoint: .bottom)
            )
            .shadow(color: .black.opacity(0.5), radius: 8, y: 5)
        }
        .contentShape(Rectangle())
    }

    /// 背表紙が横に並ぶ棚（広い画面用）
    private func shelfHorizontal(_ list: [LibraryItem], geo: GeometryProxy) -> some View {
        let size = min(geo.size.height * 0.56, 340)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: -size * 0.34) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                    shelfSpineItem(item, size: size)
                        .zIndex(Double(list.count - index))
                        .onTapGesture { onSelect(item) }
                }
            }
            .padding(.horizontal, 36)
            .frame(height: geo.size.height)
        }
        .padding(.bottom, 76)
    }

    private func shelfSpineItem(_ item: LibraryItem, size: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            jacketImage(item)
                .frame(width: size, height: size)
                .overlay(
                    LinearGradient(colors: [.white.opacity(0.16), .clear, .black.opacity(0.28)],
                                   startPoint: .leading, endPoint: .trailing)
                )
            ZStack {
                Rectangle().fill(.black.opacity(0.42))
                Text("\(item.name)  \(item.subtitle)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .rotationEffect(.degrees(-90))
                    .frame(width: size * 0.92)
            }
            .frame(width: 18, height: size)
            .clipped()
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .shadow(color: .black.opacity(0.55), radius: 14, x: 6, y: 10)
        .rotation3DEffect(.degrees(-58), axis: (x: 0, y: 1, z: 0), perspective: 0.38)
        .contentShape(Rectangle())
    }

    private func jacketImage(_ item: LibraryItem) -> some View {
        AsyncImage(url: item.imageURL) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            default:
                ZStack {
                    Color(white: 0.18)
                    Image(systemName: item.kind == .album ? "opticaldisc" : "music.note.list")
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
        }
    }

    private func reload() async {
        guard spotify.isConnected else { return }
        loading = true
        let albumResult = await spotify.fetchSavedAlbums()
        let playlistResult = await spotify.fetchPlaylists()
        albums = albumResult.items
        playlists = playlistResult.items
        needsReconnect = albumResult.needsReconnect || playlistResult.needsReconnect
        loading = false
    }
}

import SwiftUI

/// ライブラリ画面。ジャケット全面のグリッドと、背表紙が並ぶ棚（リスト）の2表示。
/// 上部に アルバム/リスト 切替、並び替え、検索。
struct LibraryView: View {
    @ObservedObject var spotify: SpotifyClient
    /// タップした項目と、その実測フレーム（全体座標）、棚表示かどうか、
    /// 棚での姿勢を決める中心からの距離 t（-1上〜+1下。グリッドでは0）
    var onSelect: (LibraryItem, CGRect, Bool, Double) -> Void
    var onOpenSettings: () -> Void
    /// 抜き出し中の項目キー。主役の元位置は空ける
    var pulledKey: String? = nil
    /// 周囲と文字を消す（参照動画: 他が消えて主役だけ残る）
    var fadeOthers: Bool = false
    /// 飛行ジャケットと入れ替えた後だけ主役を隠す。
    /// 周囲のフェード中は主役を棚の姿勢・前後関係のまま残す
    var hidePulled: Bool = false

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
    @State private var shelfScrollOffset: CGFloat = 0
    @Namespace private var tabPill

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
                colors: viewMode == .shelf
                    ? [Color(white: 0.13), Color(white: 0.02)]
                    : [Color(red: 0.48, green: 0.10, blue: 0.05),
                       Color(red: 0.20, green: 0.03, blue: 0.02)],
                center: .center, startRadius: 60, endRadius: 620
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .opacity(fadeOthers ? 0 : 1)
                    .allowsHitTesting(!fadeOthers)
                    .animation(.easeOut(duration: 0.25), value: fadeOthers)
                if searching {
                    searchField
                        .opacity(fadeOthers ? 0 : 1)
                        .animation(.easeOut(duration: 0.25), value: fadeOthers)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(y: -6))
                                .animation(Motion.small),
                            removal: .opacity.animation(Motion.screenOut)
                        ))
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
                        withAnimation(Motion.small) { tab = t }
                    } label: {
                        Text(t.rawValue)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(tab == t ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background {
                                if tab == t {
                                    Capsule().fill(Color.white)
                                        .matchedGeometryEffect(id: "tabPill", in: tabPill)
                                }
                            }
                    }
                    .buttonStyle(PressableStyle(scale: 0.97))
                }
            }
            .padding(3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))

            Spacer()

            Button {
                withAnimation(searching ? Motion.screenOut : Motion.small) {
                    searching.toggle()
                    if !searching { query = ""; searchResults = [] }
                }
            } label: {
                Image(systemName: searching ? "xmark" : "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
            }
            .buttonStyle(PressableStyle())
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
                    PullSource { frame in onSelect(item, frame, false, 0) } content: {
                        jacketImage(item)
                            .aspectRatio(1, contentMode: .fit)
                    }
                    .opacity(cellOpacity(item))
                    .animation(.easeOut(duration: 0.25), value: fadeOthers)
                    .animation(nil, value: pulledKey)
                    .animation(nil, value: hidePulled)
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
            shelfVertical(list, geo: geo)
        }
    }

    private func shelfVertical(_ list: [LibraryItem], geo: GeometryProxy) -> some View {
        // 参考画像: 黒背景にジャケットの板が積まれ、背表紙は上辺にあって
        // ジャケット色に染まり、スクロール位置で傾きが変わる。
        let width = min(geo.size.width * 0.76, geo.size.height * 0.95, 640)
        return ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                        let itemHeight: CGFloat = 84
                        let centerY = 26 + CGFloat(index) * (itemHeight + 2)
                            + itemHeight / 2 - shelfScrollOffset
                        let half = max(geo.size.height / 2, 1)
                        let t = max(-1, min(1, Double((centerY - half) / half)))
                        PullSource { frame in onSelect(item, frame, true, t) } content: {
                            ShelfTilt(t: t) {
                                shelfItem(item, width: width, t: t)
                            }
                        }
                        .opacity(cellOpacity(item))
                        .animation(.easeOut(duration: 0.25), value: fadeOthers)
                        .animation(nil, value: pulledKey)
                        .animation(nil, value: hidePulled)
                        .zIndex(-abs(t) * 100) // 中央にあるものほど前面。主役も棚本来の順序のまま
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 26)
                .padding(.bottom, 150)
            }
            .onScrollGeometryChange(for: CGFloat.self) { scrollGeo in
                scrollGeo.visibleRect.minY
            } action: { _, newValue in
                shelfScrollOffset = newValue
            }
            .refreshable { await reload() }
    }

    /// 棚の1枚。ジャケット面と背表紙は直角の2面として描く。
    /// 角度θ = -90 - t*27（背表紙側の辺が手前で最大）（tは中央からの距離、-1上〜+1下）。
    /// 中央(t=0)ではジャケット面が真横になり背表紙だけ読める。
    /// 上(t<0)では下面、下(t>0)では上面が見える。
    private func shelfItem(_ item: LibraryItem, width: CGFloat, t: Double) -> some View {
        // 背表紙の幅と位置を、表紙の手前端の投影に合わせる。
        // 端へ行くほど手前端は大きく・中心から離れるので、tから計算する。
        let faceSize = width * 0.90
        let tilt = abs(t) * 27 * Double.pi / 180
        let spineWidth = faceSize * 1.13 // 常に同じ長さ
        let signedTilt = t * 27 * Double.pi / 180
        // 背表紙は常に滑らかに動く。表紙の辺は下半分で背表紙の上端、
        // 上半分で下端に付き、中央で表紙が見えなくなる瞬間に反対側へ移る
        let spineOffset = faceSize / 2 * sin(signedTilt)
        let faceOffset: CGFloat = (t < 0 ? 1 : -1) * (8 + 9 * sin(tilt))
        return ZStack {
            // ジャケット面
            jacketImage(item)
                .frame(width: width * 0.90, height: width * 0.90)
                .rotationEffect(.degrees(t < 0 ? 90 : -90))
                .scaleEffect(x: t < 0 ? 1 : -1, y: 1)
                .overlay(
                    LinearGradient(colors: [.white.opacity(0.18), .clear, .black.opacity(0.40)],
                                   startPoint: .top, endPoint: .bottom)
                )
                .overlay(
                    LinearGradient(colors: [.clear, .white.opacity(0.14), .clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .rotation3DEffect(.degrees(-90 - t * 27), axis: (x: 1, y: 0, z: 0),
                                  anchor: .center, perspective: 0.20)
                .offset(y: faceOffset)
                .shadow(color: .black.opacity(0.6), radius: 16, y: 12)

            // 背表紙（ジャケット面と直角の面）
            ZStack {
                Color.black
                jacketImage(item)
                    .frame(width: spineWidth, height: 16)
                    .clipped()
                    .blur(radius: 3)
                    .saturation(1.25)
                    .overlay(Color.black.opacity(0.45))
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Text(item.name)
                        .font(.system(size: 10, weight: .bold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Text(item.subtitle)
                        .font(.system(size: 10))
                        .opacity(0.85)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
            }
            .frame(width: spineWidth, height: 16)
            .clipped()
            .rotation3DEffect(.degrees(-t * 27), axis: (x: 1, y: 0, z: 0),
                              anchor: .center, perspective: 0.20)
            .offset(y: spineOffset)
            .zIndex(2)
        }
        .frame(width: width, height: 84)
        .contentShape(Rectangle())
    }

    /// 背表紙が横に並ぶ棚（広い画面用）。参考動画のように
    /// ジャケットが立って、細い帯として並ぶ。
    private func shelfHorizontal(_ list: [LibraryItem], geo: GeometryProxy) -> some View {
        let size = min(geo.size.height * 0.60, 380)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: -size * 0.66) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                    PullSource { frame in onSelect(item, frame, true, 0) } content: {
                        shelfSpineItem(item, size: size)
                    }
                    .opacity(cellOpacity(item))
                    .animation(.easeOut(duration: 0.25), value: fadeOthers)
                    .animation(nil, value: pulledKey)
                    .animation(nil, value: hidePulled)
                    .zIndex(Double(list.count - index))
                }
            }
            .padding(.horizontal, 44)
            .frame(height: geo.size.height, alignment: .bottom)
            .padding(.bottom, 92)
        }
    }

    private func shelfSpineItem(_ item: LibraryItem, size: CGFloat) -> some View {
        jacketImage(item)
            .frame(width: size, height: size)
            .overlay(
                LinearGradient(colors: [.black.opacity(0.45), .clear, .white.opacity(0.14)],
                               startPoint: .leading, endPoint: .trailing)
            )
            .overlay(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.25)).frame(width: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            .shadow(color: .black.opacity(0.6), radius: 16, x: 8, y: 12)
            .rotation3DEffect(.degrees(-71), axis: (x: 0, y: 1, z: 0), perspective: 0.20)
            .frame(width: size, height: size)
            .contentShape(Rectangle())
    }

    /// 抜き出し中、主役の元位置は空け、周囲は消える（沈むのではなくフェードアウト）
    private func cellOpacity(_ item: LibraryItem) -> Double {
        // 主役は飛行ジャケットと入れ替えるまで棚に残す。
        // 先に消すと周囲のフェードに巻き込まれて薄れながら残り、
        // 黒い板が先に回るように見える
        if item.pullKey == pulledKey { return hidePulled ? 0 : 1 }
        return fadeOthers ? 0 : 1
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


/// 棚の各項目を、画面中央からの距離で傾ける。
/// 中央で最も寝て（真横に近く）、上では下面、下では上面が見える。
struct ShelfTilt<Content: View>: View {
    var t: Double
    @ViewBuilder var content: Content

    var body: some View {
        content
            .offset(y: -t * 10)
            .scaleEffect(1 - abs(t) * 0.04)
            .opacity(1 - abs(t) * 0.20)
    }
}

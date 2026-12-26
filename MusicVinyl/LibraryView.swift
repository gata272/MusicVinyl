import SwiftUI

/// ライブラリ画面。ジャケット全面のグリッドと、背表紙が並ぶ棚（リスト）の2表示。
/// 上部に アルバム/リスト 切替、並び替え、検索。
struct LibraryView: View {
    @ObservedObject var spotify: SpotifyClient
    /// タップした項目と、その実測フレーム（全体座標）、棚表示かどうか、
    /// 棚での姿勢を決める中心からの距離 t（-1上/左〜+1下/右。グリッドでは0）、
    /// 横向き棚かどうか
    var onSelect: (LibraryItem, CGRect, Bool, Double, Bool) -> Void
    var onOpenSettings: () -> Void
    /// 左端スワイプで再生画面へ戻る
    var onBack: () -> Void = {}
    /// 抜き出し中の項目キー。主役の元位置は空ける
    var pulledKey: String? = nil
    /// 棚の周囲を消す。画面端のアルバムを戻す際に前後が跳ぶ部分だけ
    var fadeOthers: Bool = false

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
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var searchResults: [LibraryItem] = []
    @State private var searchTask: Task<Void, Never>?
    @State private var shelfScrollOffset: CGFloat = 0
    /// 画面中央にある棚項目の番号。縦棚⇔横棚の切替で位置を保つ
    @State private var shelfCenterIndex = 0
    @State private var pendingCenterScroll = false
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
            // 棚の壁。グリッドは深い青の灯り、棚は静かな炭色。
            // 上に光、下に影を置いて奥行きを作る
            ZStack {
                Color(red: 0.02, green: 0.03, blue: 0.05).ignoresSafeArea()
                RadialGradient(
                    colors: viewMode == .shelf
                        ? [Color(white: 0.14), Color(white: 0.03)]
                        : [Color(red: 0.05, green: 0.14, blue: 0.42),
                           Color(red: 0.02, green: 0.04, blue: 0.14)],
                    center: UnitPoint(x: 0.5, y: 0.30),
                    startRadius: 40, endRadius: 620
                )
                .ignoresSafeArea()
                LinearGradient(colors: [.white.opacity(0.05), .clear, .black.opacity(0.45)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
            .animation(Motion.ambient, value: viewMode)

            VStack(spacing: 0) {
                topBar
                    .zIndex(5) // 棚項目のはみ出しが上部バーのタップを吸わないよう前面に
                if searching {
                    searchField
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(y: -6))
                                .animation(Motion.small),
                            removal: .opacity.animation(Motion.screenOut)
                        ))
                }
                content
                    .clipped() // 棚ジャケットのはみ出しを上部バーへ出さない
            }
        }
        .edgeSwipeBack(onBack)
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
                    .font(.body.weight(.medium))
                    .glassCircle()
            }
            .accessibilityLabel("表示と並び替え")
            .accessibilityValue("\(viewMode.rawValue)、\(sort.rawValue)")

            Spacer()

            // アルバム / リスト
            HStack(spacing: 2) {
                ForEach(Tab.allCases, id: \.rawValue) { t in
                    Button {
                        guard tab != t else { return }
                        // 切替先の棚が前のスクロール位置・中央番号を引き継がないよう戻す
                        shelfScrollOffset = 0
                        shelfCenterIndex = 0
                        pendingCenterScroll = false
                        withAnimation(Motion.small) { tab = t }
                    } label: {
                        Text(t.rawValue)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(tab == t ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 16)
                            .frame(minWidth: 76, minHeight: 38)
                            .contentShape(Capsule())
                            .background {
                                if tab == t {
                                    Capsule().fill(Color.white)
                                        .matchedGeometryEffect(id: "tabPill", in: tabPill)
                                }
                            }
                    }
                    .buttonStyle(PressableStyle(scale: 0.97))
                    .accessibilityAddTraits(tab == t ? .isSelected : [])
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
                    .font(.body.weight(.medium))
                    .contentTransition(.symbolEffect(.replace))
                    .glassCircle()
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(searching ? "検索を閉じる" : "検索")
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
                .focused($searchFocused)
                .submitLabel(.search)
                .onAppear { searchFocused = true }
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
            if !query.isEmpty {
                Button {
                    query = ""
                    searchResults = []
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("検索語を消す")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(minHeight: MVTheme.tapSize)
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
            loadingGrid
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
            grid(items).id(tab)
        } else {
            shelf(items).id(tab)
        }
    }

    private func messageView(title: String, body: String, buttonTitle: String?, action: (() -> Void)?) -> some View {
        VStack {
            Spacer()
            EmptyStateView(icon: "opticaldisc", title: title, message: body,
                           buttonTitle: buttonTitle, action: action)
            Spacer()
        }
    }

    /// 読み込み中はジャケットの並びの形だけ先に見せる
    private var loadingGrid: some View {
        VStack(spacing: 18) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 2)], spacing: 2) {
                ForEach(0..<12, id: \.self) { i in
                    ZStack {
                        Color.white.opacity(0.05 + Double(i % 3) * 0.015)
                        Image(systemName: "opticaldisc")
                            .font(.title.weight(.light))
                            .foregroundStyle(.white.opacity(0.14))
                    }
                    .aspectRatio(1, contentMode: .fit)
                }
            }
            ProgressView().tint(.white)
            Spacer()
        }
    }

    // MARK: - グリッド（ジャケット全面）

    private func grid(_ list: [LibraryItem]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 2)], spacing: 2) {
                ForEach(list) { item in
                    PullSource(onTap: { frame in onSelect(item, frame, false, 0, false) }, accessibilityLabel: "\(item.name)、\(item.subtitle)", accessibilityHint: "詳細を開く") content: {
                        jacketImage(item)
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                // ジャケットの壁に奥行きを付ける下影と輪郭
                                LinearGradient(colors: [.clear, .black.opacity(0.18)],
                                               startPoint: .center, endPoint: .bottom)
                                    .allowsHitTesting(false)
                            }
                            .overlay {
                                Rectangle().strokeBorder(.white.opacity(0.07), lineWidth: 0.5)
                                    .allowsHitTesting(false)
                            }
                    }
                    .opacity(cellOpacity(item))
                    .animation(.easeOut(duration: 0.25), value: fadeOthers)
                    .animation(nil, value: pulledKey)
                }
            }
            .padding(.bottom, 96) // ミニプレイヤー分
        }
        .refreshable { await reload() }
    }

    // MARK: - 棚（ジャケットの縦積み）

    private func shelf(_ list: [LibraryItem]) -> some View {
        GeometryReader { geo in
            // 縦横比が横に長い画面（iPhone横画面・iPad横向き等）は
            // アルバムが左右に並ぶ横向き棚、縦長画面は従来の縦棚
            let horizontal = geo.size.width > geo.size.height
            Group {
                if horizontal {
                    shelfHorizontal(list, geo: geo)
                } else {
                    shelfVertical(list, geo: geo)
                }
            }
            .onChange(of: horizontal) { _, _ in
                // 回転・リサイズで棚の向きが変わったら、
                // 中央のアルバムが大きくずれないよう同じ項目へ寄せる
                pendingCenterScroll = true
            }
        }
    }

    private func shelfVertical(_ list: [LibraryItem], geo: GeometryProxy) -> some View {
        // 参考画像: 黒背景にジャケットの板が積まれ、背表紙は上辺にあって
        // ジャケット色に染まり、スクロール位置で傾きが変わる。
        let width = min(geo.size.width * 0.76, geo.size.height * 0.95, 640)
        return ScrollViewReader { proxy in
          ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                        let itemHeight: CGFloat = 84
                        let centerY = 26 + CGFloat(index) * (itemHeight + 2)
                            + itemHeight / 2 - shelfScrollOffset
                        let half = max(geo.size.height / 2, 1)
                        let t = max(-1, min(1, Double((centerY - half) / half)))
                        PullSource(onTap: { frame in onSelect(item, frame, true, t, false) }, accessibilityLabel: "\(item.name)、\(item.subtitle)", accessibilityHint: "詳細を開く") content: {
                            ShelfTilt(t: t) {
                                shelfItem(item, width: width, t: t)
                            }
                        }
                        .opacity(cellOpacity(item))
                        .animation(.easeOut(duration: 0.25), value: fadeOthers)
                        .animation(nil, value: pulledKey)
                        .zIndex(-abs(t) * 100) // 中央にあるものほど前面（主役も棚本来の順序）
                        .id(index)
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
                // 中央の項目番号を記録（横棚へ切り替わった時に使う）
                let idx = Int(((newValue + geo.size.height / 2 - 26 - 42) / 86).rounded())
                let clamped = min(max(idx, 0), max(list.count - 1, 0))
                if clamped != shelfCenterIndex { shelfCenterIndex = clamped }
            }
            .refreshable { await reload() }
            .onAppear {
                if pendingCenterScroll {
                    pendingCenterScroll = false
                    proxy.scrollTo(min(shelfCenterIndex, max(list.count - 1, 0)),
                                   anchor: .center)
                }
            }
        }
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
                        .font(.caption2.weight(.bold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Text(item.subtitle)
                        .font(.caption2)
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

    /// 横向き棚（横長画面用）。縦棚を90°回した形で、アルバムが
    /// 左右に並んで左右スクロールし、中央が最前面、背表紙は縦の帯。
    /// tは中央からの距離（-1左〜+1右）。左半分は表紙の左辺に、
    /// 右半分は右辺に背表紙が付き、中央では背表紙だけ読める。
    private func shelfHorizontal(_ list: [LibraryItem], geo: GeometryProxy) -> some View {
        // 項目の高さ。表紙はその0.90倍（縦棚の幅に対する比と同じ）
        let height = min(geo.size.height * 0.92, 640)
        let itemWidth: CGFloat = 84
        // 最初と最後の項目も中央に来られるよう、両端に余白を取る
        let endPad = max(geo.size.width / 2 - itemWidth / 2, 26)
        return ScrollViewReader { proxy in
          ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 2) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                    let centerX = endPad + CGFloat(index) * (itemWidth + 2)
                        + itemWidth / 2 - shelfScrollOffset
                    let half = max(geo.size.width / 2, 1)
                    let t = max(-1, min(1, Double((centerX - half) / half)))
                    PullSource(onTap: { frame in onSelect(item, frame, true, t, true) }, accessibilityLabel: "\(item.name)、\(item.subtitle)", accessibilityHint: "詳細を開く") content: {
                        ShelfTilt(t: t, horizontal: true) {
                            shelfItemHorizontal(item, height: height, t: t)
                        }
                    }
                    .opacity(cellOpacity(item))
                    .animation(.easeOut(duration: 0.25), value: fadeOthers)
                    .animation(nil, value: pulledKey)
                    .zIndex(-abs(t) * 100) // 中央にあるものほど前面
                    .id(index)
                }
            }
            .frame(height: geo.size.height)
            .offset(y: -20) // ミニプレイヤーに重ならないよう少し上げる
            .padding(.leading, endPad)
            .padding(.trailing, endPad)
          }
          .onScrollGeometryChange(for: CGFloat.self) { scrollGeo in
              scrollGeo.visibleRect.minX
          } action: { _, newValue in
              shelfScrollOffset = newValue
              let idx = Int(((newValue + geo.size.width / 2 - endPad - itemWidth / 2)
                             / (itemWidth + 2)).rounded())
              let clamped = min(max(idx, 0), max(list.count - 1, 0))
              if clamped != shelfCenterIndex { shelfCenterIndex = clamped }
          }
          .refreshable { await reload() }
          .onAppear {
              if pendingCenterScroll {
                  pendingCenterScroll = false
                  proxy.scrollTo(min(shelfCenterIndex, max(list.count - 1, 0)),
                                 anchor: .center)
              }
          }
        }
    }

    /// 横向き棚の1枚。縦棚の shelfItem を軸入れ替えしたもの。
    /// 表紙はY軸回転で寝て（左半分 90+27t、右半分 -90+27t）、
    /// 背表紙は縦の帯として表紙の辺（左半分は左辺、右半分は右辺）に付く。
    /// 飛行開始姿勢（ContentView.shelfPose の横向き版）と
    /// 陰影・帯の位置・幅まで一致させる（タップで跳ばないため）。
    private func shelfItemHorizontal(_ item: LibraryItem, height: CGFloat, t: Double) -> some View {
        let faceSize = height * 0.90
        let scale = 1 - abs(t) * 0.04 // ShelfTilt
        let side = faceSize * scale
        let tilt = abs(t) * 27 * Double.pi / 180
        let spineLength = faceSize * 1.13 // 常に同じ長さ
        let faceOffset: CGFloat = (t < 0 ? 1 : -1) * (8 + 9 * sin(tilt))
        let tiltY = t < 0 ? 90 + t * 27 : -90 + t * 27
        let spineSide: CGFloat = t >= 0 ? 1 : -1
        // 背表紙帯の中心を、飛行側の帯（表紙と同じ回転行列で投影した
        // 四角形）の中心と一致させる。厚みは帯幅が16×scaleになるよう
        // 幾何から解く（ContentView.spineGeometry の横向き版と同じ計算）
        var lo = 0.0, hi = 64.0
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            let w = SpineQuadModifier.bandWidth(
                rotation: 0, tiltX: 0, tiltY: tiltY, side: side,
                spineSide: spineSide, depth: mid, perspective: 0.20)
            if w < 16 * scale { lo = mid } else { hi = mid }
        }
        let bandCenter = SpineQuadModifier.bandCenterOffset(
            rotation: 0, tiltX: 0, tiltY: tiltY, side: side,
            spineSide: spineSide, depth: (lo + hi) / 2, perspective: 0.20)
        let spineOffset = faceOffset + bandCenter.x / scale
        // 帯の面は表紙と直角なので、Y軸に27tだけ傾く。
        // 投影幅が16になるよう幅を割っておく
        let spineWidth = 16 / cos(tilt)
        return ZStack {
            // ジャケット面（絵柄は正立したままY軸で寝る）
            jacketImage(item)
                .frame(width: faceSize, height: faceSize)
                .overlay(
                    LinearGradient(colors: [.white.opacity(0.18), .clear, .black.opacity(0.40)],
                                   startPoint: t < 0 ? .leading : .trailing,
                                   endPoint: t < 0 ? .trailing : .leading)
                )
                .overlay(
                    LinearGradient(colors: [.clear, .white.opacity(0.14), .clear],
                                   startPoint: t < 0 ? .topLeading : .topTrailing,
                                   endPoint: t < 0 ? .bottomTrailing : .bottomLeading)
                )
                .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0),
                                  anchor: .center, perspective: 0.20)
                .offset(x: faceOffset)
                .shadow(color: .black.opacity(0.6), radius: 16, y: 12)

            // 背表紙（縦の帯。背景は飛行中も同じ描画）
            ZStack {
                Color.black
                jacketImage(item)
                    .frame(width: spineWidth, height: spineLength)
                    .clipped()
                    .blur(radius: 3)
                    .saturation(1.25)
                    .overlay(Color.black.opacity(0.45))
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Text(item.name)
                        .font(.caption2.weight(.bold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Text(item.subtitle)
                        .font(.caption2)
                        .opacity(0.85)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                .frame(width: max(spineLength - 28, 0))
                .rotationEffect(.degrees(-90))
            }
            .frame(width: spineWidth, height: spineLength)
            .clipped()
            .rotation3DEffect(.degrees(t * 27), axis: (x: 0, y: 1, z: 0),
                              anchor: .center, perspective: 0.20)
            .offset(x: spineOffset)
            .zIndex(2)
        }
        .frame(width: 84, height: height)
        .contentShape(Rectangle())
    }

    /// 抜き出し中、主役の元位置は空ける。周囲は画面端の戻り時だけ消える
    private func cellOpacity(_ item: LibraryItem) -> Double {
        if item.pullKey == pulledKey { return 0 }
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
    /// 横向き棚では中央からのずれを横方向に取る
    var horizontal: Bool = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .offset(x: horizontal ? -t * 10 : 0,
                    y: horizontal ? 0 : -t * 10)
            .scaleEffect(1 - abs(t) * 0.04)
            .opacity(1 - abs(t) * 0.20)
    }
}

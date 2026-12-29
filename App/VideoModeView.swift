import Observation
import SwiftUI
import WebKit

// 動画を見ながら数える画面（試作）。
// アプリの中のブラウザ（WKWebView）で YouTube などを開き、その下や上にカウンターのボタンを置く。
// iPhone では他のアプリの上にボタンを重ねられないので、動画のほうをアプリの中に持ってくる。
// - 分割：上が動画、下がボタン
// - 重ねる：動画を画面いっぱいにして、半透明のボタンを下に重ねる（たためる）

/// アプリ内ブラウザの状態
@MainActor
@Observable
final class VideoBrowser {
    static let quickLinks: [(title: String, url: String)] = [
        ("YouTube", "https://m.youtube.com"),
        ("TVer", "https://tver.jp"),
        ("ABEMA", "https://abema.tv"),
    ]

    private static let lastURLKey = "videoMode.lastURL"

    let webView: WKWebView
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    /// アドレス欄に出す文字（今のページの URL）
    var addressText = ""

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init() {
        let configuration = WKWebViewConfiguration()
        // 動画を全画面プレーヤーに切り替えず、ページの中で再生する（ボタンが隠れないように）
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = false

        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(Theme.background)
        webView.scrollView.backgroundColor = UIColor(Theme.background)

        observations = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoBack = view.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoForward = view.canGoForward }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.isLoading = view.isLoading }
            },
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let url = view.url else { return }
                    self?.addressText = url.absoluteString
                    UserDefaults.standard.set(url.absoluteString, forKey: Self.lastURLKey)
                }
            },
        ]

        let last = UserDefaults.standard.string(forKey: Self.lastURLKey) ?? Self.quickLinks[0].url
        open(last)
    }

    /// URL を開く。URL でなければ検索する
    func open(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let url: URL?
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            url = URL(string: trimmed)
        } else if trimmed.contains("."), !trimmed.contains(" ") {
            url = URL(string: "https://" + trimmed)
        } else {
            var components = URLComponents(string: "https://www.google.com/search")
            components?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
            url = components?.url
        }
        guard let url else { return }
        addressText = url.absoluteString
        webView.load(URLRequest(url: url))
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }

    func reloadOrStop() {
        if isLoading {
            webView.stopLoading()
        } else {
            webView.reload()
        }
    }
}

/// SwiftUI に WKWebView を置く
private struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct VideoModeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var browser = VideoBrowser()
    @State private var model = CounterModel.shared
    @AppStorage("videoMode.overlay") private var overlayLayout = false
    @State private var panelCollapsed = false
    @State private var bonusPicker: Role?
    @State private var tapCount = 0
    @FocusState private var addressFocused: Bool

    private var machine: Machine { model.selectedMachine }

    private var stats: PlayStats {
        PlayStats(machine: machine, data: model.current)
    }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()

            VStack(spacing: 0) {
                toolbar
                if overlayLayout {
                    ZStack(alignment: .bottom) {
                        WebViewHost(webView: browser.webView)
                        overlayPanel
                    }
                } else {
                    WebViewHost(webView: browser.webView)
                    counterPanel(translucent: false)
                }
            }

            if let kind = bonusPicker {
                BonusPickerOverlay(kind: kind) { overlap in
                    model.recordBonus(kind, overlap: overlap, totalGames: nil)
                    hidePicker()
                    tapCount += 1
                    sync()
                } onCancel: {
                    hidePicker()
                }
            }
        }
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .sensoryFeedback(.impact(weight: .light), trigger: tapCount)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    // MARK: - 上のバー（閉じる・戻る・進む・アドレス・切り替え）

    private var toolbar: some View {
        HStack(spacing: 6) {
            barButton("xmark", label: "閉じる") { dismiss() }
            barButton("chevron.backward", label: "戻る", enabled: browser.canGoBack) { browser.goBack() }
            barButton("chevron.forward", label: "進む", enabled: browser.canGoForward) { browser.goForward() }

            TextField("URL か検索", text: $browser.addressText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.webSearch)
                .submitLabel(.go)
                .focused($addressFocused)
                .font(.system(size: 14))
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onSubmit { browser.open(browser.addressText) }

            Menu {
                ForEach(VideoBrowser.quickLinks, id: \.url) { link in
                    Button(link.title) { browser.open(link.url) }
                }
                Divider()
                Button(browser.isLoading ? "読み込みを止める" : "再読み込み") { browser.reloadOrStop() }
                Divider()
                Picker("レイアウト", selection: $overlayLayout) {
                    Label("分割（上が動画）", systemImage: "rectangle.split.1x2").tag(false)
                    Label("重ねる（動画を大きく）", systemImage: "rectangle.on.rectangle").tag(true)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel("サイトとレイアウト")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Theme.band)
    }

    private func barButton(_ systemName: String, label: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(enabled ? Theme.text : Theme.subtext.opacity(0.5))
                .frame(width: 36, height: 40)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    // MARK: - カウンター

    /// 重ねるレイアウト：たためるパネル
    private var overlayPanel: some View {
        VStack(spacing: 0) {
            Button {
                panelCollapsed.toggle()
            } label: {
                Image(systemName: panelCollapsed ? "chevron.up" : "chevron.down")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 64, height: 24)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(panelCollapsed ? "ボタンを出す" : "ボタンをしまう")
            .padding(.bottom, 4)

            if !panelCollapsed {
                counterPanel(translucent: true)
            }
        }
    }

    private func counterPanel(translucent: Bool) -> some View {
        VStack(spacing: 8) {
            statsLine
            HStack(spacing: 8) {
                ForEach(machine.roles) { role in
                    roleButton(role, translucent: translucent)
                }
            }
            HStack(spacing: 8) {
                Text(model.current.lastAction.map { "直前 \($0)" } ?? "直前 なし")
                    .font(.caption)
                    .foregroundStyle(Theme.subtext)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    model.undo()
                    tapCount += 1
                    sync()
                } label: {
                    Label("取消", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(model.canUndo ? Theme.text : Theme.subtext)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 40)
                        .background(Theme.surface.opacity(translucent ? 0.7 : 1), in: Capsule())
                        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(!model.canUndo)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background {
            if translucent {
                Rectangle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
            } else {
                Theme.background
            }
        }
    }

    /// G数・ボーナス合算・ぶどう（ジャグラー以外は先頭の小役）の1行
    private var statsLine: some View {
        let third: (String, Int) = machine == .juggler
            ? ("ぶどう", stats.count(.grape))
            : (machine.roles.first?.label ?? "", machine.roles.first.map { stats.count($0) } ?? 0)
        return HStack(spacing: 14) {
            statItem("G数", "\(stats.games)")
            if machine.hasBonus {
                statItem("合算", stats.probability(stats.bonusTotal))
            }
            statItem(third.0, stats.probability(third.1))
            if machine == .juggler, let estimate = stats.settingEstimate {
                statItem("暫定", "設定\(estimate.mostLikely)")
            }
            Spacer(minLength: 0)
        }
    }

    private func statItem(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.subtext)
            Text(value)
                .font(Theme.figure(16))
                .foregroundStyle(Theme.led)
                .lineLimit(1)
        }
    }

    private func roleButton(_ role: Role, translucent: Bool) -> some View {
        Button {
            press(role)
        } label: {
            VStack(spacing: 0) {
                Text(role.label)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(role.tileLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("\(model.count(role))")
                    .font(Theme.counter(26))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(role.tileBackground.opacity(translucent ? 0.75 : 1),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(role.tileBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(role.label) \(model.count(role))回")
    }

    // MARK: - 操作（実戦画面と同じ動き）

    private func press(_ role: Role) {
        addressFocused = false
        if machine == .juggler && (role == .big || role == .reg) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { bonusPicker = role }
            return
        }
        if machine.hasBonus && (role == .big || role == .reg) {
            model.recordBonus(role, overlap: nil, totalGames: nil)
        } else {
            model.increment(role)
        }
        tapCount += 1
        sync()
    }

    private func hidePicker() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { bonusPicker = nil }
    }

    private func sync() {
        Task { await model.syncLiveActivities() }
    }
}

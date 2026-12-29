import Observation
import SwiftUI
import WebKit

// 動画を見ながら数える画面（試作）。
// アプリの中のブラウザ（WKWebView）で YouTube などを開き、その横や上にカウンターのボタンを置く。
// iPhone では他のアプリの上にボタンを重ねられないので、動画のほうをアプリの中に持ってくる。
// - 縦向き：分割（上が動画、下がボタン）／重ねる（動画を大きく、半透明のボタンを下に重ねる）
// - 横向き：動画の左右にボタンを分けて置く（両手の親指で押せる）
// - 大画面：ページの中の動画を画面いっぱいに広げ、半透明のボタンを重ねる。
//   iPhone 標準の全画面プレーヤーに切り替わるとボタンが隠れるので、サイトの全画面要求は横取りして大画面にする。

// MARK: - ページに入れる JavaScript

private enum VideoScripts {
    static let fullscreenMessage = "slotFullscreen"

    /// サイトの「全画面」要求を横取りして、アプリに知らせる（全フレーム、読み込み開始時）
    static let interceptFullscreen = """
    (function () {
      if (window.__slotFullscreenHooked) { return; }
      window.__slotFullscreenHooked = true;
      var post = function () {
        try { window.webkit.messageHandlers.\(fullscreenMessage).postMessage('enter'); } catch (e) {}
      };
      var v = HTMLVideoElement.prototype;
      v.webkitEnterFullscreen = function () { post(); };
      v.webkitEnterFullScreen = function () { post(); };
      Element.prototype.requestFullscreen = function () { post(); return Promise.resolve(); };
      Element.prototype.webkitRequestFullscreen = function () { post(); };
      Element.prototype.webkitRequestFullScreen = function () { post(); };
    })();
    """

    /// 一番大きい（再生中を優先）動画を画面いっぱいに広げる／戻す
    static func bigVideo(_ on: Bool) -> String {
        """
        (function (on) {
          var styleId = '__slot_big_style';
          var style = document.getElementById(styleId);
          document.querySelectorAll('[data-slot-big],[data-slot-big-anc]').forEach(function (el) {
            el.removeAttribute('data-slot-big'); el.removeAttribute('data-slot-big-anc');
          });
          if (!on) { if (style) { style.remove(); } return 'off'; }
          var videos = Array.prototype.slice.call(document.querySelectorAll('video'));
          if (videos.length === 0) { return 'novideo'; }
          videos.sort(function (a, b) { return b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight; });
          var target = videos.find(function (x) { return !x.paused; }) || videos[0];
          target.setAttribute('data-slot-big', '1');
          // 親要素の transform などがあると position:fixed が画面基準にならないので打ち消す
          for (var el = target.parentElement; el && el !== document.documentElement; el = el.parentElement) {
            el.setAttribute('data-slot-big-anc', '1');
          }
          if (!style) {
            style = document.createElement('style');
            style.id = styleId;
            document.documentElement.appendChild(style);
          }
          style.textContent =
            'html, body { overflow: hidden !important; }' +
            '[data-slot-big-anc] { transform: none !important; filter: none !important; contain: none !important;' +
            ' will-change: auto !important; overflow: visible !important; perspective: none !important; }' +
            'video[data-slot-big] { position: fixed !important; left: 0 !important; top: 0 !important;' +
            ' width: 100vw !important; height: 100vh !important; max-width: none !important; max-height: none !important;' +
            ' margin: 0 !important; transform: none !important; z-index: 2147483647 !important;' +
            ' background: #000 !important; object-fit: contain !important; }';
          return 'on';
        })(\(on ? "true" : "false"));
        """
    }

    private static let findVideo = """
    var v = document.querySelector('video[data-slot-big]')
      || Array.prototype.slice.call(document.querySelectorAll('video')).find(function (x) { return !x.paused; })
      || document.querySelector('video');
    """

    static let togglePlay = """
    (function () { \(findVideo) if (!v) { return null; } if (v.paused) { v.play(); } else { v.pause(); } return !v.paused; })();
    """

    static func seek(_ seconds: Int) -> String {
        """
        (function () { \(findVideo) if (!v) { return; } v.currentTime = Math.max(0, v.currentTime + (\(seconds))); })();
        """
    }
}

/// WKScriptMessageHandler を直接 VideoBrowser にすると循環参照になるので、閉包だけ持つ中継役
private final class ScriptMessageRelay: NSObject, WKScriptMessageHandler {
    var onMessage: (() -> Void)?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { onMessage?() }
    }
}

// MARK: - ブラウザの状態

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
    /// サイトが全画面にしようとしたとき
    @ObservationIgnored var onFullscreenRequest: (() -> Void)?

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private let relay = ScriptMessageRelay()

    init() {
        let configuration = WKWebViewConfiguration()
        // 動画を全画面プレーヤーに切り替えず、ページの中で再生する（ボタンが隠れないように）
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = false

        let controller = configuration.userContentController
        controller.addUserScript(WKUserScript(
            source: VideoScripts.interceptFullscreen,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        controller.add(relay, name: VideoScripts.fullscreenMessage)

        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black

        relay.onMessage = { [weak self] in self?.onFullscreenRequest?() }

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

    func setBigVideo(_ on: Bool) {
        webView.evaluateJavaScript(VideoScripts.bigVideo(on), completionHandler: nil)
    }

    func togglePlay() {
        webView.evaluateJavaScript(VideoScripts.togglePlay, completionHandler: nil)
    }

    func seek(_ seconds: Int) {
        webView.evaluateJavaScript(VideoScripts.seek(seconds), completionHandler: nil)
    }
}

/// SwiftUI に WKWebView を置く（レイアウトが変わっても同じ WKWebView を使い回す）
private struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - 画面

struct VideoModeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var browser = VideoBrowser()
    @State private var model = CounterModel.shared
    @AppStorage("videoMode.overlay") private var overlayLayout = false
    @State private var panelCollapsed = false
    @State private var bigScreen = false
    @State private var bigButtonsHidden = false
    @State private var bonusPicker: Role?
    @State private var tapCount = 0
    @FocusState private var addressFocused: Bool

    private var machine: Machine { model.selectedMachine }

    private var stats: PlayStats {
        PlayStats(machine: machine, data: model.current)
    }

    var body: some View {
        GeometryReader { proxy in
            let landscape = proxy.size.width > proxy.size.height
            ZStack {
                Color.black.ignoresSafeArea()

                if bigScreen {
                    bigScreenLayout(landscape: landscape)
                } else if landscape {
                    landscapeLayout
                } else {
                    portraitLayout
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
        }
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .statusBarHidden(bigScreen)
        .persistentSystemOverlays(bigScreen ? .hidden : .automatic)
        .sensoryFeedback(.impact(weight: .light), trigger: tapCount)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            OrientationController.allow(.allButUpsideDown)
            browser.onFullscreenRequest = { enterBigScreen() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            browser.onFullscreenRequest = nil
            OrientationController.allow(.portrait)
        }
    }

    // MARK: - レイアウト

    private var portraitLayout: some View {
        VStack(spacing: 0) {
            toolbar
            if overlayLayout {
                ZStack(alignment: .bottom) {
                    WebViewHost(webView: browser.webView)
                    overlayPanel
                }
            } else {
                WebViewHost(webView: browser.webView)
                bottomPanel(translucent: false)
            }
        }
        .background(Theme.background)
    }

    /// 横向き：左に2つ、右に2つと取消。真ん中が動画
    private var landscapeLayout: some View {
        let roles = machine.roles
        return VStack(spacing: 0) {
            toolbar
            HStack(spacing: 0) {
                sideColumn(Array(roles.prefix(2)), info: leftInfo, showUndo: false, translucent: false)
                WebViewHost(webView: browser.webView)
                sideColumn(Array(roles.dropFirst(2)), info: rightInfo, showUndo: true, translucent: false)
            }
        }
        .background(Theme.background)
    }

    /// 大画面：動画を画面いっぱいにして、半透明のボタンを重ねる
    private func bigScreenLayout(landscape: Bool) -> some View {
        let roles = machine.roles
        return ZStack {
            WebViewHost(webView: browser.webView)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                bigTopBar
                Spacer(minLength: 0)
                if !bigButtonsHidden && !landscape {
                    HStack(spacing: 8) {
                        ForEach(roles) { role in
                            roleButton(role, translucent: true, height: 64)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
            }

            if !bigButtonsHidden && landscape {
                HStack {
                    VStack(spacing: 10) {
                        ForEach(roles.prefix(2)) { role in
                            roleButton(role, translucent: true, height: 84)
                        }
                    }
                    .frame(width: 92)
                    Spacer()
                    VStack(spacing: 10) {
                        ForEach(roles.dropFirst(2)) { role in
                            roleButton(role, translucent: true, height: 84)
                        }
                    }
                    .frame(width: 92)
                }
                .padding(.horizontal, 6)
            }
        }
    }

    // MARK: - 上のバー（通常）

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

            barButton("arrow.up.left.and.arrow.down.right", label: "大画面") { enterBigScreen() }

            Menu {
                ForEach(VideoBrowser.quickLinks, id: \.url) { link in
                    Button(link.title) { browser.open(link.url) }
                }
                Divider()
                Button(browser.isLoading ? "読み込みを止める" : "再読み込み") { browser.reloadOrStop() }
                Divider()
                Picker("縦向きのレイアウト", selection: $overlayLayout) {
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

    // MARK: - 上のバー（大画面）：数字・動画の操作・取消・戻る

    private var bigTopBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                ForEach(Array((leftInfo + rightInfo).enumerated()), id: \.offset) { _, item in
                    statItem(item.0, item.1, size: 14)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(.black.opacity(0.45), in: Capsule())
            .lineLimit(1)
            .minimumScaleFactor(0.7)

            Spacer(minLength: 4)

            pillButton("gobackward.10", label: "10秒戻る") { browser.seek(-10) }
            pillButton("playpause.fill", label: "再生・一時停止") { browser.togglePlay() }
            pillButton("goforward.10", label: "10秒進む") { browser.seek(10) }
            pillButton("arrow.uturn.backward", label: "取消", enabled: model.canUndo) { undo() }
            pillButton(bigButtonsHidden ? "eye" : "eye.slash", label: bigButtonsHidden ? "ボタンを出す" : "ボタンを隠す") {
                bigButtonsHidden.toggle()
            }
            pillButton("arrow.down.right.and.arrow.up.left", label: "大画面を終える") { exitBigScreen() }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
    }

    private func pillButton(_ systemName: String, label: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(enabled ? Color.white : Color.white.opacity(0.4))
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    // MARK: - カウンター（縦向き）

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
                bottomPanel(translucent: true)
            }
        }
    }

    private func bottomPanel(translucent: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                ForEach(Array((leftInfo + rightInfo).enumerated()), id: \.offset) { _, item in
                    statItem(item.0, item.1, size: 16)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                ForEach(machine.roles) { role in
                    roleButton(role, translucent: translucent, height: 60)
                }
            }
            HStack(spacing: 8) {
                lastActionText
                Spacer(minLength: 8)
                undoButton(translucent: translucent)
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

    // MARK: - カウンター（横向き）

    private func sideColumn(_ roles: [Role], info: [(String, String)], showUndo: Bool, translucent: Bool) -> some View {
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(info.enumerated()), id: \.offset) { _, item in
                    statItem(item.0, item.1, size: 14)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(roles) { role in
                roleButton(role, translucent: translucent, height: 76)
            }
            Spacer(minLength: 0)
            if showUndo {
                undoButton(translucent: translucent)
            } else {
                lastActionText
            }
        }
        .padding(8)
        .frame(width: 108)
        .background(Theme.background)
    }

    // MARK: - 部品

    /// 左側（横向き）／前半に出す数字
    private var leftInfo: [(String, String)] {
        var items = [("G数", "\(stats.games)")]
        if machine.hasBonus {
            items.append(("合算", stats.probability(stats.bonusTotal)))
        }
        return items
    }

    /// 右側（横向き）／後半に出す数字
    private var rightInfo: [(String, String)] {
        var items: [(String, String)] = []
        if machine == .juggler {
            items.append(("ぶどう", stats.probability(stats.count(.grape))))
            if let estimate = stats.settingEstimate {
                items.append(("暫定", "設定\(estimate.mostLikely)"))
            }
        } else if let first = machine.roles.first {
            items.append((first.label, stats.probability(stats.count(first))))
        }
        return items
    }

    private func statItem(_ label: String, _ value: String, size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.subtext)
            Text(value)
                .font(Theme.figure(size))
                .foregroundStyle(Theme.led)
                .lineLimit(1)
        }
    }

    private var lastActionText: some View {
        Text(model.current.lastAction.map { "直前 \($0)" } ?? "直前 なし")
            .font(.caption)
            .foregroundStyle(Theme.subtext)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private func undoButton(translucent: Bool) -> some View {
        Button(action: undo) {
            Label("取消", systemImage: "arrow.uturn.backward")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(model.canUndo ? Theme.text : Theme.subtext)
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .background(Theme.surface.opacity(translucent ? 0.7 : 1), in: Capsule())
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!model.canUndo)
    }

    private func roleButton(_ role: Role, translucent: Bool, height: CGFloat) -> some View {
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
            .frame(maxWidth: .infinity, minHeight: height)
            .background(role.tileBackground.opacity(translucent ? 0.6 : 1),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(role.tileBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(role.label) \(model.count(role))回")
    }

    // MARK: - 操作

    private func enterBigScreen() {
        addressFocused = false
        bigScreen = true
        bigButtonsHidden = false
        browser.setBigVideo(true)
        if OrientationController.isPortrait {
            // 縦で持っていたら横に回す（あとは本体の向きに合わせて自由に回る）
            OrientationController.allow(.allButUpsideDown, rotateTo: .landscapeRight)
        }
    }

    private func exitBigScreen() {
        browser.setBigVideo(false)
        bigScreen = false
    }

    /// 実戦画面と同じ動き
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

    private func undo() {
        model.undo()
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

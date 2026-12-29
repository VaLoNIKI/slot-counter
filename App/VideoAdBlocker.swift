import Foundation
import WebKit

/// 動画モード（WKWebView）の広告ブロック。
/// 1. WKContentRuleListStore（Safari のコンテンツブロッカーと同じ仕組み）で広告・トラッカー通信を遮断
/// 2. ページ内スクリプトで YouTube 等の動画広告をミュート＆自動スキップ、広告枠を非表示
/// 3. 別タブ誘導（target="_blank"）のうち広告ドメインと思われるものを弾く
enum VideoAdBlocker {
    private static let ruleIdentifier = "slotCounter.videoAdBlock.v1"

    /// コンテンツブロッカーの JSON ルール（Apple の Safari Content Blocker 仕様：ASCII のみ）
    static let contentRulesJSON: String = {
        let adDomains: [String] = [
            "doubleclick\\.net",
            "googlesyndication\\.com",
            "googleadservices\\.com",
            "google-analytics\\.com",
            "googletagmanager\\.com",
            "adservice\\.google\\.com",
            "adservice\\.google\\.co\\.jp",
            "pagead2\\.googlesyndication\\.com",
            "tpc\\.googlesyndication\\.com",
            "adclick\\.g\\.doubleclick\\.net",
            "googleads\\.g\\.doubleclick\\.net",
            "static\\.doubleclick\\.net",
            "ads\\.youtube\\.com",
            "ad\\.doubleclick\\.net",
            "amazon-adsystem\\.com",
            "adnxs\\.com",
            "criteo\\.com",
            "criteo\\.net",
            "outbrain\\.com",
            "taboola\\.com",
            "pubmatic\\.com",
            "rubiconproject\\.com",
            "openx\\.net",
            "casalemedia\\.com",
            "smartadserver\\.com",
            "teads\\.tv",
            "moatads\\.com",
            "scorecardresearch\\.com",
            "quantserve\\.com",
            "adsrvr\\.org",
            "demdex\\.net",
            "omtrdc\\.net",
            "imrworldwide\\.com",
            "popads\\.net",
            "popcash\\.net",
            "exoclick\\.com",
            "juicyads\\.com",
            "trafficjunky\\.net",
            "adsterra\\.com",
            "propellerads\\.com",
            "mgid\\.com",
            "revcontent\\.com",
            // 日本の主要アドネットワーク・配信タグ
            "i-mobile\\.co\\.jp",
            "microad\\.jp",
            "microad\\.net",
            "fluct\\.jp",
            "adingo\\.jp",
            "geniee\\.jp",
            "genieesspv\\.jp",
            "nend\\.net",
            "ad-stir\\.com",
            "logly\\.co\\.jp",
            "popin\\.cc",
            "uzou\\.jp",
            "yads\\.c\\.yimg\\.jp",
            "yads\\.yjtag\\.yahoo\\.co\\.jp",
            "b92\\.yahoo\\.co\\.jp",
            "b97\\.yahoo\\.co\\.jp",
            "ad-v\\.jp",
            "a8\\.net",
            "valuecommerce\\.com",
            "impact-ad\\.jp",
            "fout\\.jp",
            "ladsp\\.com",
            "gmossp-sp\\.jp",
            "glossom\\.co\\.jp",
            "fivecdm\\.com",
            "maio\\.jp",
            "zucks\\.net",
            "im-apps\\.net",
            "fam-ad\\.com",
            "d-ap\\.net",
            "ad-generation\\.jp",
            "socdm\\.com",
            "amoad\\.com",
            "kauli\\.net",
            "mediamath\\.com",
            "tapad\\.com",
        ]

        var rules: [[String: Any]] = adDomains.map { domain in
            [
                "trigger": [
                    "url-filter": "^https?://([^/]+\\.)?\(domain)(/|$|\\?)",
                    "load-type": ["third-party"],
                ],
                "action": ["type": "block"],
            ]
        }

        // YouTube の広告リクエスト（動画本体は止めずに広告ログ・広告枠エンドポイントだけ止める）
        let youtubeAdPaths = [
            "^https?://([^/]+\\.)?youtube\\.com/pagead/",
            "^https?://([^/]+\\.)?youtube\\.com/ptracking",
            "^https?://([^/]+\\.)?youtube\\.com/api/stats/ads",
            "^https?://([^/]+\\.)?youtube\\.com/youtubei/v1/log_event",
        ]
        for pattern in youtubeAdPaths {
            rules.append([
                "trigger": ["url-filter": pattern],
                "action": ["type": "block"],
            ])
        }

        // 一般的な広告枠の非表示
        rules.append([
            "trigger": ["url-filter": "^https?://"],
            "action": [
                "type": "css-display-none",
                "selector": "ins.adsbygoogle, [id^='google_ads_iframe'], [id^='div-gpt-ad-'], iframe[src*='doubleclick.net'], iframe[src*='googlesyndication.com'], ytm-promoted-sparkles-web-renderer, ytm-promoted-video-renderer, ytm-companion-ad-renderer, ytd-ad-slot-renderer, ytd-promoted-sparkles-web-renderer, ytd-display-ad-renderer, .ytp-ad-overlay-container, .ytp-ad-message-container",
            ],
        ])

        guard
            let data = try? JSONSerialization.data(withJSONObject: rules, options: []),
            let text = String(data: data, encoding: .utf8)
        else {
            return "[]"
        }
        return text
    }()

    /// ルールリストをコンパイルして取得する
    @MainActor
    static func compileRuleList() async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: ruleIdentifier,
                encodedContentRuleList: contentRulesJSON
            ) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }

    /// ページ内に仕込む広告対策スクリプト（特に YouTube の動画内広告スキップ・ミュート・広告枠非表示）
    static func userScript(enabled: Bool) -> String {
        """
        (function () {
          window.__slotAdBlockEnabled = \(enabled ? "true" : "false");
          if (window.__slotAdBlockInstalled) { return; }
          window.__slotAdBlockInstalled = true;

          var styleId = '__slot_adblock_css';
          var cssText = [
            'ytm-promoted-sparkles-web-renderer',
            'ytm-promoted-video-renderer',
            'ytm-companion-ad-renderer',
            'ytm-statement-banner-renderer',
            'ad-slot-renderer',
            'ytd-ad-slot-renderer',
            'ytd-promoted-sparkles-web-renderer',
            'ytd-display-ad-renderer',
            'ytd-in-feed-ad-layout-renderer',
            '.ytp-ad-overlay-container',
            '.ytp-ad-message-container',
            '.ytp-ad-image-overlay',
            'ins.adsbygoogle',
            '[id^="google_ads_iframe"]',
            '[id^="div-gpt-ad-"]'
          ].join(',') + ' { display: none !important; }';

          function syncStyle() {
            var existing = document.getElementById(styleId);
            if (window.__slotAdBlockEnabled) {
              if (!existing && document.documentElement) {
                var style = document.createElement('style');
                style.id = styleId;
                style.textContent = cssText;
                document.documentElement.appendChild(style);
              }
            } else if (existing) {
              existing.remove();
            }
          }

          window.__slotSetAdBlock = function (on) {
            window.__slotAdBlockEnabled = !!on;
            syncStyle();
          };

          var isYouTube = /(^|\\.)youtube\\.com$/i.test(location.hostname);
          var mutedByAdBlock = false;
          var savedPlaybackRate = 1.0;

          function handleYouTubeAds() {
            if (!window.__slotAdBlockEnabled || !isYouTube) { return; }
            var player = document.querySelector('#movie_player, .html5-video-player');
            var adShowing = !!(player && (player.classList.contains('ad-showing') || player.classList.contains('ad-interrupting')));
            var video = (player && player.querySelector('video')) || document.querySelector('video');

            if (adShowing) {
              var skipSelectors = [
                '.ytp-skip-ad-button',
                '.ytp-ad-skip-button-modern',
                '.ytp-ad-skip-button',
                'button[aria-label*="スキップ"]',
                'button[aria-label*="Skip"]'
              ];
              for (var i = 0; i < skipSelectors.length; i++) {
                var btn = document.querySelector(skipSelectors[i]);
                if (btn && btn.offsetParent !== null) {
                  try { btn.click(); } catch (e) {}
                }
              }
              if (video) {
                if (!video.muted) {
                  video.muted = true;
                  mutedByAdBlock = true;
                }
                if (video.playbackRate < 8) {
                  savedPlaybackRate = video.playbackRate || 1.0;
                }
                try {
                  if (isFinite(video.duration) && video.duration > 0.5 && video.currentTime < video.duration - 0.2) {
                    video.currentTime = video.duration - 0.1;
                  }
                  video.playbackRate = 16;
                } catch (e) {}
              }
            } else if (video) {
              if (mutedByAdBlock) {
                video.muted = false;
                mutedByAdBlock = false;
              }
              if (video.playbackRate > 4) {
                video.playbackRate = savedPlaybackRate || 1.0;
              }
            }
          }

          syncStyle();
          setInterval(function () {
            syncStyle();
            handleYouTubeAds();
          }, 300);
        })();
        """
    }

    static func toggleScript(enabled: Bool) -> String {
        "if (window.__slotSetAdBlock) { window.__slotSetAdBlock(\(enabled ? "true" : "false")); }"
    }

    /// 別タブで開こうとした URL が明らかな広告・トラッカー誘導かどうか
    static func isLikelyAdURL(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        let blockedKeywords = [
            "doubleclick.net",
            "googlesyndication.com",
            "googleadservices.com",
            "adservice.google",
            "amazon-adsystem.com",
            "popads.net",
            "popcash.net",
            "exoclick.com",
            "juicyads.com",
            "trafficjunky.net",
            "adsterra.com",
            "propellerads.com",
            "i-mobile.co.jp",
            "nend.net",
            "a8.net",
            "valuecommerce.com",
            "criteo.com",
            "outbrain.com",
            "taboola.com",
            "mgid.com",
        ]
        return blockedKeywords.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

import WebKit

@MainActor
enum WebContentBlocker {
    static let identifier = "com.axoneur.mactv.content-blocker"

    static let rules = """
    [
      {
        "trigger": {
          "url-filter": ".*",
          "if-domain": [
            "*doubleclick.net",
            "*googleadservices.com",
            "*googlesyndication.com",
            "*adnxs.com",
            "*adsrvr.org",
            "*criteo.com",
            "*taboola.com",
            "*outbrain.com",
            "*pubmatic.com",
            "*rubiconproject.com",
            "*openx.net",
            "*amazon-adsystem.com",
            "*scorecardresearch.com"
          ],
          "load-type": ["third-party"]
        },
        "action": { "type": "block" }
      }
    ]
    """

    static func install(on webView: WKWebView) async throws {
        guard let list = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: identifier,
            encodedContentRuleList: rules
        ) else {
            throw NSError(
                domain: identifier,
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "WebKit returned no compiled content blocker."]
            )
        }
        webView.configuration.userContentController.add(list)
    }
}

enum YouTubeAdSkip {
    static let script = """
    (() => {
      const skip = () => {
        for (const selector of [
          '.ytp-ad-skip-button',
          '.ytp-skip-ad-button',
          '.ytp-ad-skip-button-modern',
          'ytm-ad-skip-button'
        ]) {
          const button = document.querySelector(selector);
          if (button && !button.disabled) { button.click(); return; }
        }
      };
      setInterval(skip, 700);
      document.addEventListener('yt-navigate-finish', skip);
    })();
    """
}

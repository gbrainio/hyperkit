import WebKit

/// The shared cookie store, settled across web views.
///
/// Every `ShellScreen` uses `WKWebsiteDataStore.default()`, so a cookie one
/// web view receives is in the store for all of them, but WebKit carries it
/// to the others asynchronously, and a navigation that starts before it
/// arrives goes out without it. Reading every cookie back and setting it
/// again is the documented way to force that delivery: `setCookie`
/// completes only once every web view on the store has it.
public enum ShellCookies {
    @MainActor
    public static func settle() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies = await store.allCookies()
        for cookie in cookies {
            await store.setCookie(cookie)
        }
    }
}

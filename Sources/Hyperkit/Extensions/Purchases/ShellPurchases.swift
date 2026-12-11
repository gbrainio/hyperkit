import Foundation
import WebKit
import os
#if canImport(StoreKit)
import StoreKit
#endif
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Buying through the App Store for a page (protocol: "Purchases"). The page
/// names the products (its server knows what it sells); the app asks the
/// App Store, shows the system's sheet, and hands back the transaction as
/// Apple signed it, for the page's server to verify. The app knows no
/// product, keeps no record of what was bought and decides nothing by it.
///
/// The page asks through `window.shellPurchases` and hears back through
/// `shell:purchases` window events. The App Store's account is the whole
/// app's, so what it says on its own (a renewal, a purchase approved later,
/// a refund) is heard once for the app and told to every page that has
/// asked about purchases.
@MainActor
public final class ShellPurchases: ShellExtension {
    public static let kind = "purchases"
    nonisolated static let log = Logger(subsystem: "Hyperkit", category: "purchases")

    /// Whether this app can offer purchases: it is an app (not a tool or a
    /// test runner, which the App Store sells nothing to) with the bundle
    /// identifier the store knows an app by, on a system with StoreKit. No
    /// setting: the page says what is for sale, and an app that sells
    /// nothing is asked for nothing.
    public nonisolated static func available(in bundle: Bundle) -> Bool {
        #if canImport(StoreKit)
        return bundle.bundleIdentifier != nil && bundle.bundleURL.pathExtension == "app"
        #else
        return false
        #endif
    }

    /// Where products and transactions come from: the App Store, or a
    /// stand-in under test.
    static var store: any ShellStorefront = ShellPurchases.appStore

    static var appStore: any ShellStorefront {
        #if canImport(StoreKit)
        return AppStorefront()
        #else
        return NoStorefront()
        #endif
    }

    /// The one listener to what the App Store says unasked, for the life of
    /// the app.
    private static var listener: Task<Void, Never>?
    /// The pages that have asked about purchases: they hear what arrives.
    private static var asked: [Weak] = []
    /// What arrived with no such page to tell, by product, newest kept:
    /// handed to the first page that asks. Not finished until then, so a
    /// purchase nobody was told of is offered again by the App Store.
    static var untold: [String: ShellPurchase] = [:]

    private final class Weak {
        weak var value: ShellPurchases?
        init(_ value: ShellPurchases) { self.value = value }
    }

    /// Start (or start again, on another storefront) hearing what the App
    /// Store says on its own.
    static func listen() {
        listener?.cancel()
        let updates = store.updates()
        listener = Task { @MainActor in
            for await purchase in updates {
                if Task.isCancelled { return }
                await arrived(purchase)
            }
        }
    }

    /// A verified transaction nobody asked for just now: told to each page
    /// that has asked about purchases, and finished once one has heard.
    static func arrived(_ purchase: ShellPurchase) async {
        asked.removeAll { $0.value?.page == nil }
        let pages = asked.compactMap { $0.value }
        guard !pages.isEmpty else {
            untold[purchase.id] = purchase
            return
        }
        var heard = false
        for page in pages where await page.post(["type": "purchase", "purchase": purchase.body]) { heard = true }
        if heard { await purchase.finish() } else { untold[purchase.id] = purchase }
    }

    private weak var page: WKWebView?
    private var hasAsked = false

    public init(page: WKWebView) {
        self.page = page
        if Self.listener == nil { Self.listen() }
    }

    // MARK: The page's requests

    /// One `{kind: "purchases", op, id, ...}` message from the page.
    public func receive(_ message: [String: Any]) {
        Task { await answer(message) }
    }

    /// Answers one request; awaited whole by the tests.
    func answer(_ message: [String: Any]) async {
        guard let op = message["op"] as? String else { return }
        let id = message["id"] as? Int
        let ids = (message["ids"] as? [Any])?.compactMap { $0 as? String }
        let store = Self.store
        var body: [String: Any] = ["type": op]
        if let id { body["id"] = id }
        var finish: [ShellPurchase] = []

        switch op {
        case "products":
            do {
                body["products"] = try await store.products(ids ?? []).map(\.body)
            } catch {
                Self.log.error("products: \(error.localizedDescription, privacy: .public)")
                body["products"] = [[String: Any]]()
                body["error"] = error.localizedDescription
            }
        case "buy":
            let outcome = await Self.buy(message, from: store)
            if case .bought(let purchase) = outcome { finish = [purchase] }
            body.merge(outcome.body) { _, new in new }
        case "current":
            body["purchases"] = await store.current(ids).map(\.body)
        case "restore":
            do {
                try await store.sync()
            } catch {
                // Signing in was cancelled or the store did not answer:
                // what the device already knows is still the answer.
                Self.log.notice("restore: \(error.localizedDescription, privacy: .public)")
                body["error"] = error.localizedDescription
            }
            body["purchases"] = await store.current(ids).map(\.body)
        case "manage":
            await store.manage(from: page)
        default:
            // An op from a page newer than this app: answered, so its
            // promise does not wait for ever.
            body["type"] = "unknown"
            body["op"] = op
        }

        let heard = await post(body)
        // Finished only once the page has it: a transaction the page never
        // heard of is offered again by the App Store.
        if heard { for purchase in finish { await purchase.finish() } }
        took()
    }

    /// One purchase, from the page's `{product, account?}`.
    static func buy(_ message: [String: Any], from store: any ShellStorefront) async -> ShellBuying {
        guard let product = message["product"] as? String, !product.isEmpty else {
            return .failed("No product was named.")
        }
        var account: UUID?
        if let given = message["account"] as? String {
            guard let uuid = UUID(uuidString: given) else { return .failed("The account is not a UUID.") }
            account = uuid
        }
        return await store.buy(product, account: account)
    }

    /// This page has asked about purchases: from now on it hears what the
    /// App Store says on its own, starting with what nobody was there for.
    private func took() {
        if !hasAsked {
            hasAsked = true
            Self.asked.append(Weak(self))
        }
        guard !Self.untold.isEmpty else { return }
        let waiting = Self.untold.values.sorted { $0.id < $1.id }
        Self.untold = [:]
        Task { for purchase in waiting { await Self.arrived(purchase) } }
    }

    // MARK: To the page

    /// One event to this screen's page; whether the page took it.
    @discardableResult
    func post(_ body: [String: Any]) async -> Bool {
        guard let page,
              let data = try? JSONSerialization.data(withJSONObject: body),
              let json = String(data: data, encoding: .utf8)
        else { return false }
        let took = try? await page.evaluateJavaScript("window.__shellPurchases ? (window.__shellPurchases(\(json)), true) : false")
        return took as? Bool ?? false
    }

    /// The page's half: `window.shellPurchases`, there from the document's
    /// start so a page can tell at once that it may offer buying here, and
    /// the `shell:purchases` events it hears back on.
    public static let script = """
    (function() {
      if (window.shellPurchases) { return; }
      var post = function(msg) {
        msg.kind = "purchases";
        try { window.webkit.messageHandlers.shell.postMessage(msg); } catch (e) {}
      };
      var next = 1, waiting = {};
      var ask = function(msg, pick) {
        return new Promise(function(resolve) {
          msg.id = next++;
          waiting[msg.id] = function(detail) { resolve(pick(detail)); };
          post(msg);
        });
      };
      var list = function(ids) { return Array.isArray(ids) ? ids.map(String) : null; };
      var purchases = function(detail) { return detail.purchases || []; };
      var api = {
        available: true,
        products: function(ids) {
          return ask({op: "products", ids: list(ids) || []}, function(detail) { return detail.products || []; });
        },
        buy: function(id, opts) {
          var msg = {op: "buy", product: String(id)};
          if (opts && opts.account) { msg.account = String(opts.account); }
          return ask(msg, function(detail) {
            if (detail.status === "bought" && detail.purchase) {
              return {status: "bought", id: detail.purchase.id, receipt: detail.purchase.receipt, expires: detail.purchase.expires};
            }
            if (detail.status === "cancelled" || detail.status === "pending") { return {status: detail.status}; }
            return {status: "failed", reason: detail.reason || "This app cannot do that."};
          });
        },
        current: function(ids) { return ask({op: "current", ids: list(ids)}, purchases); },
        restore: function(ids) { return ask({op: "restore", ids: list(ids)}, purchases); },
        manage: function() { return ask({op: "manage"}, function() { return true; }); }
      };
      Object.defineProperty(window, "shellPurchases", {value: api});
      window.__shellPurchases = function(detail) {
        if (typeof detail.id === "number" && waiting[detail.id]) {
          waiting[detail.id](detail);
          delete waiting[detail.id];
        }
        window.dispatchEvent(new CustomEvent("shell:purchases", {detail: detail}));
      };
      var mark = function() { document.documentElement.classList.add("shell-purchases"); };
      if (document.documentElement) { mark(); } else { document.addEventListener("DOMContentLoaded", mark); }
    })();
    """
}

// MARK: What the page is told

/// How long: a subscription's term, or an introductory offer's.
public struct ShellPeriod: Sendable, Equatable {
    public var unit: String
    public var count: Int

    public init(unit: String, count: Int) {
        self.unit = unit
        self.count = count
    }

    var body: [String: Any] { ["unit": unit, "count": count] }
}

/// A product as the App Store describes it to this customer, in their
/// language and currency.
public struct ShellProduct: Sendable, Equatable {
    /// An introductory offer this customer may still take.
    public struct Intro: Sendable, Equatable {
        /// `free_trial`, `pay_as_you_go` or `pay_up_front`.
        public var kind: String
        public var period: ShellPeriod
        public var price: String

        public init(kind: String, period: ShellPeriod, price: String) {
            self.kind = kind
            self.period = period
            self.price = price
        }
    }

    public var id: String
    public var name: String
    public var description: String
    /// The price as the App Store writes it: "$4.99".
    public var price: String
    /// A subscription's term; `nil` for anything bought once.
    public var period: ShellPeriod?
    public var intro: Intro?

    public init(id: String, name: String, description: String, price: String, period: ShellPeriod? = nil, intro: Intro? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.price = price
        self.period = period
        self.intro = intro
    }

    var body: [String: Any] {
        [
            "id": id, "name": name, "description": description, "price": price,
            "period": period?.body ?? NSNull(),
            "intro": intro.map { ["kind": $0.kind, "period": $0.period.body, "price": $0.price] as [String: Any] } ?? NSNull(),
        ]
    }
}

/// A transaction the App Store's signature was checked on, on the device.
/// `receipt` is the transaction as Apple signed it (a JWS): the page's
/// server verifies it again, and is the one that decides what it unlocks.
public struct ShellPurchase: Sendable {
    public var id: String
    public var receipt: String
    public var expires: Date?
    /// Tells the App Store the purchase was handed over.
    var finish: @Sendable () async -> Void

    public init(id: String, receipt: String, expires: Date? = nil, finish: @escaping @Sendable () async -> Void = {}) {
        self.id = id
        self.receipt = receipt
        self.expires = expires
        self.finish = finish
    }

    /// `expires` in milliseconds since 1970, as a page's `Date` counts.
    var body: [String: Any] {
        [
            "id": id, "receipt": receipt,
            "expires": expires.map { NSNumber(value: Int64(($0.timeIntervalSince1970 * 1000).rounded())) } ?? NSNull(),
        ]
    }
}

/// How a purchase went.
public enum ShellBuying: Sendable {
    case bought(ShellPurchase)
    /// The person closed the sheet.
    case cancelled
    /// Someone else must approve it (Ask to Buy, the bank): it arrives
    /// later as a `purchase` event, or never.
    case pending
    case failed(String)

    var body: [String: Any] {
        switch self {
        case .bought(let purchase): return ["status": "bought", "purchase": purchase.body]
        case .cancelled: return ["status": "cancelled"]
        case .pending: return ["status": "pending"]
        case .failed(let reason): return ["status": "failed", "reason": reason]
        }
    }
}

/// The App Store as the extension needs it. Every transaction it hands
/// over is one whose signature the system verified.
protocol ShellStorefront: Sendable {
    /// The products the store knows among `ids`, in the order asked.
    func products(_ ids: [String]) async throws -> [ShellProduct]
    func buy(_ id: String, account: UUID?) async -> ShellBuying
    /// What the customer is entitled to now: among `ids`, or all of it.
    func current(_ ids: [String]?) async -> [ShellPurchase]
    /// Ask the App Store afresh (the person may be asked to sign in).
    func sync() async throws
    /// The system's page for the person's subscriptions.
    @MainActor func manage(from page: WKWebView?) async
    /// What the App Store says on its own, for as long as it is listened to.
    func updates() -> AsyncStream<ShellPurchase>
}

/// A system with no StoreKit: nothing is for sale. (The extension is not
/// offered there, so no page asks.)
struct NoStorefront: ShellStorefront {
    func products(_ ids: [String]) async throws -> [ShellProduct] { [] }
    func buy(_ id: String, account: UUID?) async -> ShellBuying { .failed("This app cannot do that.") }
    func current(_ ids: [String]?) async -> [ShellPurchase] { [] }
    func sync() async throws {}
    func manage(from page: WKWebView?) async {}
    func updates() -> AsyncStream<ShellPurchase> { AsyncStream { $0.finish() } }
}

#if canImport(StoreKit)
/// StoreKit 2.
struct AppStorefront: ShellStorefront {
    func products(_ ids: [String]) async throws -> [ShellProduct] {
        guard !ids.isEmpty else { return [] }
        let found = try await Product.products(for: ids)
        var described: [String: ShellProduct] = [:]
        for product in found {
            // Only an offer this customer can still take is shown to them.
            let eligible = await product.subscription?.isEligibleForIntroOffer ?? false
            described[product.id] = ShellProduct(product, eligibleForIntro: eligible)
        }
        return ids.compactMap { described.removeValue(forKey: $0) }
    }

    func buy(_ id: String, account: UUID?) async -> ShellBuying {
        do {
            guard let product = try await Product.products(for: [id]).first else {
                return .failed("The App Store does not know this product.")
            }
            var options: Set<Product.PurchaseOption> = []
            if let account { options.insert(.appAccountToken(account)) }
            switch try await product.purchase(options: options) {
            case .success(let result):
                guard let purchase = ShellPurchase(result) else {
                    return .failed("The App Store's signature on the purchase could not be verified.")
                }
                return .bought(purchase)
            case .userCancelled: return .cancelled
            case .pending: return .pending
            @unknown default: return .failed("The App Store answered in a way this app does not know.")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func current(_ ids: [String]?) async -> [ShellPurchase] {
        var found: [ShellPurchase] = []
        for await result in Transaction.currentEntitlements {
            guard let purchase = ShellPurchase(result) else { continue }
            if let ids, !ids.contains(purchase.id) { continue }
            found.append(purchase)
        }
        return found
    }

    func sync() async throws { try await AppStore.sync() }

    @MainActor
    func manage(from page: WKWebView?) async {
        #if os(iOS)
        guard let scene = page?.window?.windowScene else { return }
        do {
            try await AppStore.showManageSubscriptions(in: scene)
        } catch {
            ShellPurchases.log.error("manage: \(error.localizedDescription, privacy: .public)")
        }
        #elseif os(macOS)
        if let url = URL(string: "https://apps.apple.com/account/subscriptions") { NSWorkspace.shared.open(url) }
        #endif
    }

    func updates() -> AsyncStream<ShellPurchase> {
        AsyncStream { continuation in
            let task = Task {
                for await result in Transaction.updates {
                    if let purchase = ShellPurchase(result) { continuation.yield(purchase) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension ShellPurchase {
    /// Only a transaction StoreKit verified; anything else is nothing.
    init?(_ result: VerificationResult<Transaction>) {
        guard case .verified(let transaction) = result else {
            ShellPurchases.log.error("a transaction that did not verify was dropped")
            return nil
        }
        self.init(
            id: transaction.productID,
            receipt: result.jwsRepresentation,
            expires: transaction.expirationDate,
            finish: { await transaction.finish() }
        )
    }
}

extension ShellPeriod {
    init(_ period: Product.SubscriptionPeriod) {
        self.init(unit: Self.unit(period.unit), count: period.value)
    }

    static func unit(_ unit: Product.SubscriptionPeriod.Unit) -> String {
        switch unit {
        case .day: return "day"
        case .week: return "week"
        case .month: return "month"
        case .year: return "year"
        @unknown default: return "unknown"
        }
    }
}

extension ShellProduct {
    init(_ product: Product, eligibleForIntro: Bool) {
        let subscription = product.subscription
        self.init(
            id: product.id,
            name: product.displayName,
            description: product.description,
            price: product.displayPrice,
            period: subscription.map { ShellPeriod($0.subscriptionPeriod) },
            intro: eligibleForIntro ? subscription?.introductoryOffer.flatMap(Intro.init) : nil
        )
    }
}

extension ShellProduct.Intro {
    /// `nil` for a way of paying this app does not know: no offer is shown
    /// rather than a wrong one.
    init?(_ offer: Product.SubscriptionOffer) {
        guard let kind = Self.kind(offer.paymentMode) else { return nil }
        self.init(kind: kind, period: Self.length(offer), price: offer.displayPrice)
    }

    static func kind(_ mode: Product.SubscriptionOffer.PaymentMode) -> String? {
        switch mode {
        case .freeTrial: return "free_trial"
        case .payAsYouGo: return "pay_as_you_go"
        case .payUpFront: return "pay_up_front"
        default: return nil
        }
    }

    /// The whole of the offer: three months at a monthly price is three
    /// months, not one.
    static func length(_ offer: Product.SubscriptionOffer) -> ShellPeriod {
        ShellPeriod(unit: ShellPeriod.unit(offer.period.unit), count: offer.period.value * max(1, offer.periodCount))
    }
}
#endif

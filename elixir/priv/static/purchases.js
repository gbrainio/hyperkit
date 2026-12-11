// Hyperkit purchases, the page's half (docs/extensions.md, protocol
// "Purchases"): buying through the App Store, through the app's
// `window.shellPurchases`. In a browser, and in an app that cannot sell,
// there is no store: `available()` is false, the lists are empty and `buy`
// fails, so a page offers its own way of paying (or none).
//
//   import {available, products, buy, current, restore, manage, onPurchase}
//     from "hyperkit/elixir/priv/static/purchases.js"
//
//   if (available()) {
//     const [plan] = await products(["pro.monthly"])
//     // plan: {id, name, description, price: "$4.99",
//     //        period: {unit: "month", count: 1} | null,
//     //        intro: {kind: "free_trial", period: {unit: "week", count: 1}, price: "Free"} | null}
//     const bought = await buy(plan.id, {account})      // account: a UUID your server knows this person by
//     // {status: "bought", id, receipt, expires} | {status: "cancelled"}
//     //   | {status: "pending"} | {status: "failed", reason}
//     if (bought.status === "bought") sendToServer(bought.receipt)
//   }
//   const stop = onPurchase(({id, receipt, expires}) => sendToServer(receipt))
//
// `receipt` is the transaction as Apple signed it (a JWS). Send it to your
// server, which verifies the signature and decides what it unlocks; a page
// believes nothing it is handed. `expires` is milliseconds since 1970, or
// null for what does not end: for showing, never for deciding.

const shell = () => window.shellPurchases

// Whether this page can sell through the App Store here.
export const available = () => !!shell()

// What the App Store knows of these product ids, for this customer: an id
// it does not know is absent. `intro` is there only when this customer may
// still take the introductory offer.
export const products = ids => shell() ? shell().products(ids) : Promise.resolve([])

// The system's sheet for one product. `account`, a UUID, comes back inside
// the signed receipt (appAccountToken), so your server knows whose it is.
export const buy = (id, {account} = {}) =>
  shell() ? shell().buy(id, {account}) : Promise.resolve({status: "failed", reason: "There is no store here."})

// What the customer is entitled to now, [{id, receipt, expires}]: among
// `ids`, or all of it. A renewed subscription's newest receipt is here.
export const current = ids => shell() ? shell().current(ids) : Promise.resolve([])

// Asks the App Store afresh (the person may be asked to sign in), then
// answers as `current` does. For a "Restore purchases" button, on a press.
export const restore = ids => shell() ? shell().restore(ids) : Promise.resolve([])

// The system's own page for the person's subscriptions. True once it has
// been shown (and, on an iPhone or iPad, closed: ask `current()` again).
export const manage = () => shell() ? shell().manage() : Promise.resolve(false)

// What the App Store says on its own while this page is open: a renewal, a
// purchase approved later, a refund. A page hears these once it has asked
// about purchases (any call above). Returns a function that stops hearing.
export const onPurchase = heard => {
  const listen = e => { if (e.detail?.type === "purchase" && e.detail.purchase) heard(e.detail.purchase) }
  window.addEventListener("shell:purchases", listen)
  return () => window.removeEventListener("shell:purchases", listen)
}

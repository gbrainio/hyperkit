<!-- label: Purchases -->
# In-app purchases, from a web page

A page can sell through the App Store. The server names the products, the app
shows the system's own sheet, and what was bought comes back signed by Apple
for the server to check.

## A delivery pass

The grocery app sells a Delivery Pass: free delivery on every order, monthly.
The pass's page asks the App Store for its price in the customer's own
currency, and offers to buy it:

```js
if (window.shellPurchases) {
  const [pass] = await window.shellPurchases.products(["delivery_pass_monthly"])
  price.textContent = pass.price           // "$9.99", as the store writes it

  buy.onclick = async () => {
    const result = await window.shellPurchases.buy(pass.id, {account: customerUUID})
    if (result.status === "bought") await sendToServer(result.receipt)
  }
}
```

The customer sees Apple's own purchase sheet, pays with Face ID, and the page
gets back the transaction as Apple signed it.

## The receipt is for the server

The page posts the receipt to its server, and the server checks Apple's
signature and reads the product, the expiry and the customer from it before
it turns on free delivery. The app knows no product, keeps no record and
unlocks nothing. Everything a customer is owed lives where the rest of their
account lives.

## Restore and manage

`restore()` asks the App Store again, for a customer on a new phone.
`manage()` opens the system's page for their subscriptions.

## In a browser

There is no `window.shellPurchases`, so the page sells the pass its own way,
with the shop's own checkout.

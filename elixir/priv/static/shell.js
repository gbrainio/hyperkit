// Hyperkit's page helpers that are not a feature of their own: small pieces
// every page in the shell (and its browser twin) ends up needing.
//
//   import {settle, openOutside} from "hyperkit/elixir/priv/static/shell.js"

// A page that fills its window never scrolls, but WebKit moves the document
// to bring a field being typed in above the keys, and leaves it moved
// afterwards: a blank band under the page, or, where the window already
// ends at the keys (the app, a home-screen web app), the field at the top
// of the screen over a blank page. This puts the document back.
//
//   settle({page: ".h-page", pinned: () => html.classList.contains("app")})
//
// `page`: a selector for the element that fills the window; nothing is done
// on a page without one. `pinned`: whether the window already ends where
// the keys begin (the document is put back even while a field is focused);
// by default, inside the app. Where not pinned (a browser), the document is
// put back only once no field is focused.
//
// A native hold of the document's scroll view in place of this passed every
// simulator check and failed on a phone (0.33.0, pulled in 0.33.1).
export const settle = ({page, pinned = () => !!window.webkit?.messageHandlers?.shell} = {}) => {
  const put = () => {
    const moved = scrollY || visualViewport?.offsetTop
    if (!moved || !page || !document.querySelector(page)) return
    if (pinned() || !document.activeElement?.matches("input, textarea")) scrollTo(0, 0)
  }
  addEventListener("scroll", put, {passive: true})
  visualViewport?.addEventListener("scroll", put)
  visualViewport?.addEventListener("resize", put)
  addEventListener("focusin", () => setTimeout(put, 50))
  addEventListener("focusout", () => setTimeout(put, 50))
  return put
}

// Open an https address outside: the app hands it to the system's browser,
// a browser opens a new tab. Done by clicking a link that says so
// (data-shell="external"), so it is one way of opening, the same as a tap.
export const openOutside = url => {
  if (!/^https:\/\//.test(url || "")) return false
  const a = document.createElement("a")
  a.href = url; a.target = "_blank"; a.rel = "noopener"
  a.setAttribute("data-shell", "external")
  a.hidden = true
  document.body.appendChild(a); a.click(); a.remove()
  return true
}

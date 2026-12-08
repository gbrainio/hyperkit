// Says on the page what the app told it it drew (data-shell-drawn on
// <html>), as "<page>: <roles>", so a UI test reads it where a person
// would. "-" is told nothing drawn; "(not told)" is no attribute at all,
// which is a browser or a build before 0.18.0.
(function () {
  function say() {
    var out = document.getElementById("drawn");
    if (!out) { return; }
    var html = document.documentElement;
    var roles = html.hasAttribute("data-shell-drawn") ? (html.getAttribute("data-shell-drawn") || "-") : "(not told)";
    out.textContent = (document.body.getAttribute("data-page") || "?") + ": " + roles;
  }
  document.addEventListener("DOMContentLoaded", function () {
    var out = document.createElement("p");
    out.id = "drawn";
    document.body.insertBefore(out, document.body.firstChild);
    say();
    new MutationObserver(say).observe(document.documentElement, { attributes: true, attributeFilter: ["data-shell-drawn"] });
  });
})();

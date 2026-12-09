// Which microphone dictation hears through: a menu off the chevron beside
// the microphone (or a right click on it), as the model's is off its name.
//
// The app knows the microphones (Hyperkit's `shellDictation.inputs()`,
// protocol "Dictation"): the system's input is the default and follows the
// system; a person may pin one, which the app keeps and hears through
// whenever it is connected. While the menu is open each input's level moves
// with what it hears (a Mac measures them all; an iPhone only the one a
// session hears through), so the one that hears you is the one that moves.

const KIND_ICONS = {
  // A laptop.
  builtIn: '<rect x="4" y="5" width="16" height="11" rx="1.5"/><path d="M2 19h20"/>',
  // A microphone on a stand.
  usb: '<rect x="9" y="2.5" width="6" height="10" rx="3"/><path d="M6 10.5a6 6 0 0 0 12 0M12 16.5V20M8.5 21h7"/>',
  // Earbuds.
  bluetooth: '<circle cx="7.5" cy="7.5" r="3.5"/><path d="M10 10v9.5"/><circle cx="16.5" cy="7.5" r="3.5"/><path d="M14 10v9.5"/>',
  headset: '<path d="M4 15v-3a8 8 0 0 1 16 0v3"/><rect x="3" y="14" width="4" height="6" rx="1.5"/><rect x="17" y="14" width="4" height="6" rx="1.5"/>',
  phone: '<rect x="7" y="2.5" width="10" height="19" rx="2.5"/><path d="M11 18.5h2"/>',
  display: '<rect x="3" y="4" width="18" height="12" rx="1.5"/><path d="M9 20h6M12 16v4"/>',
  car: '<path d="M5 16V11l2-5h10l2 5v5M3 16h18v3H3zM7.5 13h.01M16.5 13h.01"/>',
  virtual: '<path d="M4 12h2l2-5 3 10 3-8 2 3h4"/>',
  other: '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5.5 11a6.5 6.5 0 0 0 13 0M12 17.5V21"/>'
}
// The menu's parts, by class: an app styles these (or passes its own).
export const CLASSES = {
  menu: "hyperkit-mic-menu",
  heading: "hyperkit-mic-heading",
  choice: "hyperkit-mic-choice",
  chosen: "hyperkit-mic-chosen",
  icon: "hyperkit-mic-icon",
  name: "hyperkit-mic-name",
  note: "hyperkit-mic-note",
  connecting: "hyperkit-mic-connecting",
  meter: "hyperkit-mic-meter",
  tick: "hyperkit-mic-tick"
}

const icon = (kind, cls) =>
  `<svg class="${cls}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${KIND_ICONS[kind] || KIND_ICONS.other}</svg>`

const esc = text => String(text).replace(/[&<>"']/g, c => `&#${c.charCodeAt(0)};`)

export const micPicker = ({mic, pick, classes = {}}) => {
  const api = window.shellDictation
  if (!pick || !api?.inputs) return {destroy() {}}
  const c = {...CLASSES, ...classes}

  let info = null, menu = null, renew = null, shown = {}, pending = null, closing = null
  const open = () => !!menu

  // Worth showing where there is a choice: more than one microphone, or a
  // pinned one that is not connected (so the person can see why).
  const offer = () => {
    pick.hidden = !info || !(info.inputs.length > 1 || info.missing)
  }

  // Which input is being opened: from the pick until it hears (an iPhone
  // over Continuity takes seconds). Shown on its row and on the microphone.
  const connecting = () => info?.connecting ?? pending
  const listening = () => mic.dataset.state === "listening"
  const mark = () => mic.toggleAttribute("data-connecting", !!(info?.connecting || (pending && listening())))

  const row = ({id, name, note, kind, on, level, wait}) => `
    <button type="button" role="menuitemradio" aria-checked="${on}" data-input="${esc(id ?? "")}"
      class="${c.choice} ${on ? c.chosen : ""}">
      ${icon(kind, c.icon)}
      <span class="${c.name}">
        <span>${esc(name)}</span>
        ${wait ? `<span class="${c.connecting}">Connecting…</span>`
          : note ? `<span class="${c.note}">${esc(note)}</span>` : ""}
      </span>
      ${level === undefined || wait ? "" : `<i class="${c.meter}" data-meter="${esc(level)}" aria-hidden="true"><b></b></i>`}
      <span class="${c.tick}" aria-hidden="true">${on ? "✓" : ""}</span>
    </button>`

  const draw = () => {
    if (!menu || !info) return
    const fallback = info.inputs.find(i => i.default)
    const quiet = i => !info.meters || i.kind === "bluetooth" || i.kind === "phone"
    const opening = listening() || info.connecting ? connecting() : null
    const rows = [row({
      id: "", kind: fallback?.kind || "other", on: !info.selected,
      wait: !!opening && !info.selected && opening === fallback?.id,
      name: "System default",
      note: fallback ? fallback.name : null,
      level: fallback && !quiet(fallback) ? fallback.id : undefined
    })]
    for (const input of info.inputs) {
      rows.push(row({
        id: input.id, kind: input.kind, on: info.selected === input.id, name: input.name,
        wait: !!opening && info.selected === input.id && opening === input.id,
        // The ones not measured until they hear (a Mac does not open
        // AirPods' microphone only to measure it).
        note: info.meters && quiet(input) ? "Moves while dictating" : null,
        level: quiet(input) && input.id !== info.using ? undefined : input.id
      }))
    }
    if (info.missing) {
      rows.push(row({id: info.selected, kind: "other", on: true, name: info.missing,
        note: "Not connected: the system default hears until it is back"}))
    }
    menu.innerHTML = `<p class="${c.heading}">Microphone</p>${rows.join("")}`
    place()
    paint()
  }

  // The levels as they come, eased so a bar breathes rather than flickers.
  let levels = {}
  const paint = () => {
    if (!menu) return
    for (const bar of menu.querySelectorAll("[data-meter]")) {
      const id = bar.dataset.meter
      const raw = levels[id] || 0
      const target = raw <= 0 ? 0 : Math.min(1, Math.sqrt(raw) * 1.6)
      const was = shown[id] || 0
      const now = was + (target - was) * (target > was ? 0.6 : 0.3)
      shown[id] = now
      bar.style.setProperty("--m", now.toFixed(3))
      bar.toggleAttribute("data-live", raw > 0.02)
    }
  }

  const place = () => {
    if (!menu) return
    // Over the chevron, its right edge at the pill's, and never past the
    // window's edges.
    const at = pick.getBoundingClientRect()
    const width = menu.offsetWidth
    const left = Math.max(8, Math.min(at.right + 4 - width, window.innerWidth - 8 - width))
    menu.style.left = left + "px"
    menu.style.right = "auto"
    // Above it where it fits (a box at the foot of the page), else below.
    if (at.top - 16 >= menu.offsetHeight || at.top > window.innerHeight / 2) {
      menu.style.top = "auto"
      menu.style.bottom = (window.innerHeight - at.top + 8) + "px"
    } else {
      menu.style.bottom = "auto"
      menu.style.top = (at.bottom + 8) + "px"
    }
  }

  const show = () => {
    if (menu) return
    menu = document.createElement("div")
    menu.setAttribute("role", "menu")
    menu.setAttribute("aria-label", "Microphone")
    menu.className = c.menu
    // Placed by the script (beside the chevron); its look is the app's.
    menu.style.position = "fixed"
    document.body.append(menu)
    pick.setAttribute("aria-expanded", "true")
    levels = {}
    shown = {}
    place()
    draw()
    refresh()
    api.meter?.(true)
    renew = setInterval(() => api.meter?.(true), 4000)
    menu.addEventListener("click", choose)
    setTimeout(() => {
      document.addEventListener("pointerdown", away, true)
      document.addEventListener("keydown", escape, true)
      addEventListener("resize", place)
    })
  }

  const hide = () => {
    clearTimeout(closing)
    if (!menu) return
    clearInterval(renew)
    api.meter?.(false)
    menu.remove()
    menu = null
    pick.setAttribute("aria-expanded", "false")
    document.removeEventListener("pointerdown", away, true)
    document.removeEventListener("keydown", escape, true)
    removeEventListener("resize", place)
  }

  const away = e => { if (!menu?.contains(e.target) && !pick.contains(e.target)) hide() }
  const escape = e => { if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); hide(); pick.focus() } }

  const choose = e => {
    const choice = e.target.closest("[data-input]")
    if (!choice) return
    const id = choice.dataset.input || null
    if (id === (info.selected || null)) return hide()
    api.select(id)
    // Ticked at once; the app's `inputs` confirms it. Listening, the new
    // microphone is opened, and the menu stays until it hears.
    info = {...info, selected: id, missing: null}
    pending = listening() ? (id || info.inputs.find(i => i.default)?.id || null) : null
    mark()
    draw()
    clearTimeout(closing)
    // Not listening, nothing to open: the tick is the answer. Listening, it
    // waits for the app, and stops saying "Connecting" if it never answers.
    closing = pending
      ? setTimeout(() => { pending = null; mark(); draw() }, 10000)
      : setTimeout(hide, 220)
  }
  // The app says the input is open (or another): connecting is over.
  const settled = () => {
    if (!pending || info?.connecting) return
    pending = null
    mark()
    draw()
    clearTimeout(closing)
    closing = setTimeout(hide, 500)
  }

  const refresh = () => api.inputs().then(got => { info = got; offer(); draw() }).catch(() => {})

  const heard = e => {
    const d = e.detail
    if (d.type === "inputs") { info = d; offer(); mark(); draw(); settled() }
    else if (d.type === "meters") { levels = d.levels || {}; paint() }
    else if (d.type === "level" && info?.using) {
      // The session's own level, for the input it hears through, where the
      // app does not send meters for it (an iPhone).
      if (!info.meters) { levels = {[info.using]: d.level}; paint() }
    }
  }
  addEventListener("shell:dictation", heard)

  const toggle = () => (open() ? hide() : show())
  const context = e => { if (!pick.hidden) { e.preventDefault(); show() } }
  pick.addEventListener("click", toggle)
  mic.addEventListener("contextmenu", context)
  refresh()

  return {
    destroy() {
      hide()
      removeEventListener("shell:dictation", heard)
      pick.removeEventListener("click", toggle)
      mic.removeEventListener("contextmenu", context)
    }
  }
}

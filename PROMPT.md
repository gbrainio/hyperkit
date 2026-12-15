Add Hyperkit to this project so our server-rendered web app runs as a native iPhone, iPad and Mac app.

Hyperkit (https://github.com/hyperkitapp/hyperkit) is a Swift package. The app is a SwiftUI frame around web views of our own pages. The server says what the native chrome is, with HTML attributes, meta tags and response headers that a browser ignores. Read these two pages before you write anything, and follow them over anything you remember:

- https://github.com/hyperkitapp/hyperkit/blob/main/README.md
- https://github.com/hyperkitapp/hyperkit/blob/main/docs/protocol.md

If the skills in https://github.com/hyperkitapp/hyperkit/tree/main/skills are installed, use them: hyperkit-adopt for this work, hyperkit-verify for step 4, hyperkit-debug when the app and the browser disagree.

Do the work in this order and stop after each step to show me what changed.

1. Look at this project and tell me: the web framework and how pages navigate (full page loads, LiveView, Turbo, Livewire, Inertia), where the main navigation and the page header are rendered, and how people sign in. If the framework is not Phoenix LiveView, say so, and say which parts of docs/protocol.md section 7 apply and that they have not been run in an app yet.

2. Server: mark up what we already render. Do not build new pages.
   - Put data-shell-tabs on the main nav and data-shell-tab plus data-shell-icon on its links, with aria-current="page" on the selected one. Three to five tabs.
   - Mark the page header with data-shell-chrome="header" and its title with data-shell-title.
   - Add CSS that hides the page header under .shell-toolbar (every window the app opens) and the web nav under .shell-native (an iPhone, or an iPad window under 768px), and pads the page bottom by var(--shell-inset-bottom, 0px).
   - Pick one flow that should be a sheet (settings, a new-item form) and declare it with data-shell="sheet" on its link and the sheet presentation on every page of the flow.
   - Rows and summaries that open a page of their own should be real links that say how they open (data-shell="push" or "sheet"): the app then previews them when pressed and held, with nothing more to write.
   - Pictures need nothing: an <img> that is not inside a link opens in the app's own viewer when tapped. Give it srcset with the full-size file as its largest candidate, give decorative ones alt="", and do not wrap a picture in a link just to show it larger. A link to a PDF or a picture opens in the viewer too.
   - If pages change without a page load and the framework is not LiveView, add the small adapter from docs/protocol.md that dispatches phx:navigate, phx:page-loading-start and phx:page-loading-stop.

3. App: create an Xcode project (iOS 26 and macOS 26, SwiftUI) that depends on https://github.com/hyperkitapp/hyperkit from 0.36.0. Use the app code in the README. Set the origin to our dev server, userAgentProduct to "<OurApp>Shell", and openExternally for each platform. Set CADisableMinimumFrameDurationOnPhone to true in the iOS Info.plist so the app runs at 120 Hz on ProMotion iPhones. If any page has a file input, put NSCameraUsageDescription and NSMicrophoneUsageDescription in the iOS Info.plist, or iOS ends the app when the camera is chosen. No routes, paths or URLs in Swift beyond the origin.

4. Check it. Run the app in the simulator against the dev server and walk the list in docs/protocol.md section 9. Then open the same pages in a browser and confirm nothing changed there. Show me a screenshot of the app and of the browser.

Rules:
- The server declares, the app renders. Never add a route table, a path list or URL building to the app.
- Every declaration must be harmless in a browser. If a change alters what the web shows, undo it and tell me.
- Do not change sign-in, sessions or cookies without asking me first.
- If something in the docs does not match what the package does, stop and tell me rather than working around it.

<!-- label: Dictation -->
# Dictation, on the device

Any text box can take speech. The app turns it into text with the device's own
speech models, so the words are heard on the iPhone, iPad or Mac and never
leave it. One line in the app's Info.plist turns it on.

## A note for the driver

At checkout in the grocery app, there is a box for the driver. The customer
has a bag of shopping in one hand, so they tap the microphone and say it:
"Leave it with the neighbour at number twelve, the dog is friendly." The words
appear in the box as they talk, the newest ones lighter until the model
settles on them.

The page offers the microphone only where there is something to hear it.
The app puts `window.shellDictation` on every page before its scripts run;
a browser has none:

```js
if (window.shellDictation) { /* show the microphone */ }
```

## The whole message box, in a line

The Phoenix package has the page's half: the words drawn as they are heard, a
microphone that moves with the voice, and a choice of microphone.

```js
import {dictate}
  from "hyperkit/elixir/priv/static/dictation.js"

dictate({box: noteForDriver, mic: micButton})
```

## It knows your words

Product names a speech model has never heard can be handed to it as context,
so "Comté" comes out as Comté:

```js
window.shellDictation.start({vocabulary: ["Comté", "Taleggio", "burrata"]})
```

## It follows the person

There is one session for the whole app. Start talking in the note for the
driver, tap over to the basket to check something, and the words can come
with you.

## Any microphone

Headphones, a USB microphone, or an iPhone held up to a Mac, picked from a
menu with a level beside each.

## It respects the room

It goes on while the person switches apps, and stops when the device sleeps
or after a silence, keeping what was said.

## In a browser

There is no `window.shellDictation`, so the page shows no microphone, or
offers a dictation of its own.

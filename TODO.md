Random ideas for features, or a set of bugs or polishes that could be done.

## Features

- Switch profiles automatically by the app in front, as a follow-up to manual profiles. Open questions from when it was deferred: what apps without a profile get (a fallback profile, or keep the last one), and whether to wait for the pen and fingers to lift before switching, so a profile with a different drawing area can't move the cursor mid-stroke.

## Bugs

- Krita's colour sampler (eyedropper) shows up when the side button sends ⌘Z, though never from the real keyboard. Held, it flashed briefly on every press. Since the Hold choice, ⌘Z defaults to once, and now the sampler sometimes, apparently at random, stays on after the undo until the next press. Cause, as traced through Qt's and Krita's source: the side button's sample sends a pen move without ⌘ just before ⌘ and Z, all at once. Qt handles key presses straight away and pen moves from a queue, so Krita gets ⌘, Z, then a pen move saying no ⌘. It re-checks the modifiers, forgets the Z (it can only poll modifiers and a few keys), and treats ⌘ as held alone, which is the sampler after its 100 ms delay. With once, ⌘ is released in the same instant, so it likely depends on whether macOS's shared modifier state has caught up with that release when Krita re-checks; if not, Krita's record of held keys stays out of step until the next press. Tried: pressing the keys before the sample's pen move, which fixed the flash but left the sampler stuck after every release, because the pen moves after the release carried ⌘, apparently copied from macOS's shared modifier state (a test showed a posted ⌘ staying there after its release); reverted. A fix needs to know how posted events write that shared state, or a workaround on Krita's side.

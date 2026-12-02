Random ideas for features, or a set of bugs or polishes that could be done.

## Features

- Switch profiles automatically by the app in front, as a follow-up to manual profiles. Open questions from when it was deferred: what apps without a profile get (a fallback profile, or keep the last one), and whether to wait for the pen and fingers to lift before switching, so a profile with a different drawing area can't move the cursor mid-stroke.

## Bugs

- Krita briefly shows the colour sampler when the side button sends ⌘Z, but not when the real keyboard does. The side button's sample sends a pen move without ⌘ just before ⌘ and Z, all at once. Qt handles key presses straight away and pen moves from a queue, so Krita gets ⌘, Z, then a pen move saying no ⌘. It re-checks the modifiers, forgets the Z (it can only poll modifiers and a few keys), and treats ⌘ as held alone, which is the sampler after its 100 ms delay. Pressing the keys before the sample's move fixed the flash, but releases then left the sampler stuck until a real ⌘ press or mouse move: the pen moves after the release carried ⌘, apparently copied from macOS's shared modifier state, which posted events can leave stuck at ⌘ (a test showed a posted ⌘ staying there after its release). Reverted, as a rare flash is better than a stuck sampler. A fix needs to know how posted events write that shared state, and to give pen moves the real keyboard's modifiers without the bridge's own feeding back.

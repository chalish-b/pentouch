# PenTouch

Use an Android tablet and its pen as a drawing tablet for your Mac, with touch gestures and custom shortcuts.

<!-- Clip: hands and Mac screen together. Draw in Krita, move, zoom and turn the canvas in one gesture, draw again, then undo with a two-finger tap. -->

Move, zoom and rotate the canvas with two fingers, like on a trackpad. Tap with two fingers to undo and three to redo, or set the taps to custom shortcuts. You can also put buttons on the screen for the shortcuts you use most, like the eraser or mirroring the canvas.

Separate profiles allow you to create different shortcuts, buttons, and drawing areas for different apps and use cases.

<!-- Screenshot: the Settings window, with a few tablet buttons set up. -->
<!-- Photo: the same buttons on the tablet. -->

## Installing

You need an Apple silicon Mac with macOS 15 or later, and a tablet with a pen and Android 14 or later. So far it's only been tested on a Samsung tablet with an S Pen.

1. Install adb with [Homebrew](https://brew.sh): `brew install android-platform-tools`
2. Download [PenTouch](https://github.com/chalish-b/pentouch/releases) and move it to Applications. macOS will block it the first time you open it. Click **Done**, then go to **Privacy & Security** in System Settings and click **Open Anyway**.
3. Turn on [USB debugging](https://developer.android.com/studio/debug/dev-options#enable) on the tablet and plug it in.

### Krita plugin

Krita only takes one trackpad gesture at a time. With the plugin, you can move, zoom and rotate the canvas all at once.

Download it from the [same page](https://github.com/chalish-b/pentouch/releases), import the zip in Krita with **Import Python Plugin from File** in the **Tools** menu under **Scripts**, and restart Krita.

---

[Build it yourself](docs/development.md)

[MIT license](LICENSE)

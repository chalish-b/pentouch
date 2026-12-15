# PenTouch

Use an Android tablet and its pen as a drawing tablet for your Mac, with touch gestures and custom shortcuts.

<!-- Clip: hands and Mac screen together. Draw in Krita, move, zoom and turn the canvas in one gesture, draw again, then undo with a two-finger tap. -->

Move, zoom and rotate the canvas with two fingers, like on a trackpad. Tap with two fingers to undo and three to redo, or set the taps to custom shortcuts. You can also put buttons on the screen for the shortcuts you use most, like the eraser or mirroring the canvas.

Separate profiles allow you to create different shortcuts, buttons, and drawing areas for different apps and use cases.

<!-- Screenshot: the Settings window, with a few tablet buttons set up. -->
<!-- Photo: the same buttons on the tablet. -->

## Installing

You need an Apple silicon Mac with macOS 15 or later, and a tablet with a pen and Android 14 or later. So far it's only been tested on a Samsung tablet with an S Pen.

1. Download Google's [Android tools for Mac](https://developer.android.com/tools/releases/platform-tools#downloads) and unzip them. In Finder, choose **Go to Folder** from the **Go** menu and enter `~/Library`. Make a folder there called `Android`, and one called `sdk` inside it, unless they already exist. Move the `platform-tools` folder into `sdk`.
2. Download [PenTouch](https://github.com/chalish-b/pentouch/releases), unzip it and move it to Applications.
3. Open it. macOS will block it, because it isn't notarized by Apple. Open **Privacy & Security** in System Settings, scroll down and click **Open Anyway**.
4. Allow PenTouch under **Accessibility** when macOS asks, so it can control the pointer and press shortcuts.
5. On the tablet, find **Build number** in Settings and tap it seven times. On Samsung, it's in **About tablet**, under **Software information**. Then turn on **USB debugging** under **Developer options**.
6. Plug the tablet into the Mac and allow USB debugging when it asks. PenTouch does the rest, and stays in the menu bar.

### Krita plugin

Krita only takes one trackpad gesture at a time. With the plugin, you can move, zoom and rotate the canvas all at once.

Download the plugin from the [same page](https://github.com/chalish-b/pentouch/releases) and keep it zipped. In Krita, open the **Tools** menu, choose **Import Python Plugin from File** under **Scripts**, pick the zip, enable the plugin when asked, and restart Krita.

---

[Build it yourself](docs/development.md)

[MIT license](LICENSE)

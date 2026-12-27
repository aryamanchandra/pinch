# Pinch

Pinch to zoom in any Mac app, including the ones that ignore it, like Claude and most other Electron apps.

<img src="docs/demo.gif" width="600" alt="Pinching over an app with tiny text enlarges it around the pointer, scrolling moves the view, and pinching back returns to normal">

This is an animation, because screen recordings don't show the zoom.

<img src="docs/panel.png" width="300" alt="Pinch's settings, where you choose whether pinching zooms the screen or the app">

Put the pointer on what you want to see and pinch. The whole screen zooms in around it, up to 12×. Scroll with two fingers to move around. Moving the pointer doesn't move the view, so you can click and type as usual. To zoom back out, pinch or double-tap with two fingers.

As in a browser, scrolling moves the zoomed view first. Once there's nothing more to see that way, the next scroll goes to the app.

Apps that already zoom well by themselves, such as browsers, Preview and Figma, keep their own pinch. To change that for an app, switch to it and open Pinch from the menu bar. You can also hold Control while pinching to zoom the screen in any app.

[Download for macOS 27 or later](https://apps.aryamanchandra.com/pinch), on Apple silicon.

The first time you open it, click **Allow Accessibility** and switch Pinch on in System Settings. It starts by itself, and lives in the menu bar. If the menu bar is too full to show it, open Pinch again to see its settings.

## Privacy

macOS asks you to allow accessibility, since that's the only way to see a pinch before the app under it does. Pinch only looks at trackpad gestures, and at scrolling while you're zoomed in. It never sees what you type, saves only its settings, and has no network code.

## Limits

- It enlarges the picture on screen, so small text gets bigger but not sharper.
- Screenshots and recordings show the screen at its normal size.
- It zooms one display at a time, the one the pointer is on.
- It stays out of the way while macOS's own Zoom is zoomed in.
- It returns the screen to normal when you lock it or the Mac goes to sleep.
- It uses private macOS calls, the same ones as macOS's own Zoom, so a macOS update could break it. It can't go on the App Store.
- If it's force-quit while zoomed in, the screen stays zoomed. Open it again to fix that.

## Build

Needs Xcode's command line tools. There are no dependencies.

```bash
./build.sh install   # build, copy to /Applications and open
./build.sh           # build only
build/Pinch.app/Contents/MacOS/Pinch --selftest   # quit Pinch first and keep your hands off the trackpad for about 20 seconds
```

`./release.sh` makes the installer. `./release.sh --notarize` makes the one to share, using the developer account you're signed in to in Xcode.

`Zoom.swift` zooms the screen, `Gesture.swift` catches the pinches, `App.swift` is the menu bar app, and `SelfTest.swift` has the tests.

## Licence

[MIT](LICENSE)

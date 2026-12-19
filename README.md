# Arnuo

Simple image viewer for macOS.

<picture>
  <img alt="Arnuo showing a photo with the thumbnail strip at the bottom" src="./images/screenshot_light.webp">
</picture>

## :thumbsup: Features

- Wheel zoom and panning
- Browsing the other images in the same folder
- Comparing up to four images side by side
- Editing: crop, adjustments, filters, markup and background removal (saved as a copy)
- Support for [16 image formats](#framed_picture-supported-formats), including camera RAW
- Available in [30 languages](#globe_with_meridians-languages)

## :inbox_tray: Download

You can download the latest version of _Arnuo_ from the releases page here:
[https://github.com/sprout2000/arnuo/releases](https://github.com/sprout2000/arnuo/releases)

_Arnuo_ requires macOS 14 Sonoma or later. Download the file for your Mac:

| Mac                                  | File                         |
| :----------------------------------- | :--------------------------- |
| Mac with Apple silicon (M1 or later) | `Arnuo-<version>-arm64.zip`  |
| Intel-based Mac                      | `Arnuo-<version>-x86_64.zip` |

To check which Mac you have, choose Apple menu > **About This Mac**. **Chip** shows Apple silicon (such as Apple M1), and **Processor** shows an Intel processor.

### Installation

1. Download the file for your Mac from the releases page and open it to unzip _Arnuo_.
2. Move _Arnuo_ to your **Applications** folder.
3. Open _Arnuo_.

_Arnuo_ is signed and notarized by Apple. The first time you open it, macOS asks whether you want to open an app downloaded from the internet. Click **Open**.

## :green_book: Usage

### :keyboard: Keyboard Shortcuts

|                                   Key                                   | Function                                           |
| :---------------------------------------------------------------------: | :------------------------------------------------- |
| <kbd>J</kbd>, <kbd>Ctrl</kbd>+<kbd>N</kbd>, <kbd>Cmd</kbd>+<kbd>→</kbd> | Next Image                                         |
| <kbd>K</kbd>, <kbd>Ctrl</kbd>+<kbd>P</kbd>, <kbd>Cmd</kbd>+<kbd>←</kbd> | Previous Image                                     |
|               <kbd>Home</kbd> (<kbd>Fn</kbd>+<kbd>←</kbd>)              | First Image                                        |
|               <kbd>End</kbd> (<kbd>Fn</kbd>+<kbd>→</kbd>)               | Last Image                                         |
|                       <kbd>←</kbd>, <kbd>→</kbd>                        | Previous / Next Image, or Pan When Zoomed In       |
|                       <kbd>↑</kbd>, <kbd>↓</kbd>                        | Pan When Zoomed In                                 |
|                       <kbd>+</kbd>, <kbd>I</kbd>                        | Zoom In                                            |
|                       <kbd>-</kbd>, <kbd>O</kbd>                        | Zoom Out                                           |
|                              <kbd>0</kbd>                               | Fit to Window                                      |
|                              <kbd>1</kbd>                               | Actual Size (1:1)                                  |
|               <kbd>H</kbd>, <kbd>Ctrl</kbd>+<kbd>G</kbd>                | Show / Hide Thumbnails                             |
|                       <kbd>Cmd</kbd>+<kbd>O</kbd>                       | Open File                                          |
|                       <kbd>Cmd</kbd>+<kbd>E</kbd>                       | Edit Image                                         |
|                       <kbd>Cmd</kbd>+<kbd>C</kbd>                       | Copy Image                                         |
|              <kbd>Shift</kbd>+<kbd>Cmd</kbd>+<kbd>S</kbd>               | Save As                                            |
|              <kbd>Shift</kbd>+<kbd>Cmd</kbd>+<kbd>T</kbd>               | Recognize Text                                     |
|                       <kbd>Cmd</kbd>+<kbd>P</kbd>                       | Print                                              |
|                    <kbd>Cmd</kbd>+<kbd>Delete</kbd>                     | Move to Trash                                      |
|                       <kbd>Cmd</kbd>+<kbd>Z</kbd>                       | Undo Move to Trash                                 |
|                       <kbd>Cmd</kbd>+<kbd>,</kbd>                       | Settings                                           |
|                       <kbd>Cmd</kbd>+<kbd>W</kbd>                       | Close the Window (Quits Arnuo)                     |
|               <kbd>Ctrl</kbd>+<kbd>Cmd</kbd>+<kbd>F</kbd>               | Enter / Exit Full Screen                           |
|                             <kbd>Esc</kbd>                              | End Comparison / Stop Slideshow / Exit Full Screen |

The arrow keys switch images when the image fits the window, and pan the image when it is zoomed in. Hold <kbd>Shift</kbd> to pan faster.

### :computer_mouse: Mouse Operations

|              Mouse              | Function                                           |
| :-----------------------------: | :------------------------------------------------- |
|              Drag               | Pan                                                |
|              Wheel              | Zoom In / Out                                      |
|        Two-Finger Scroll        | Zoom In / Out (Trackpad)                           |
|              Pinch              | Zoom In / Out (Trackpad)                           |
| Two-Finger Swipe (Left / Right) | Previous / Next Image (Trackpad, when Slide is on) |
|          Double Click           | Fit to Window                                      |
|  Wheel on the Thumbnail Strip   | Scroll the Thumbnails Sideways                     |
|       Drag a Thumbnail Out      | Hand the Image File to Another App (as a Copy)     |

### :desktop_computer: Toolbars

- **Top toolbar**: Open, Rotate Right, Share, Print, Edit, More (Save As, Resize Image, Copy Image, Recognize Text, Set as Desktop Picture and Open With) and Move to Trash
- **Bottom toolbar**: Thumbnails, Slideshow, image information, Exif information, zoom controls and Full Screen

To show the Exif information of the current image, click the ⓘ button in the center of the bottom toolbar.

When the folder has more than one image, the Previous (‹) and Next (›) buttons appear on the left and right of the image while the pointer is over it.

The More button (…) in the top toolbar and the File menu have these commands:

- **Save As**: Save a copy of the current image in JPEG, PNG, HEIC or TIFF. A rotated image is saved in the rotated orientation, and the Exif information is kept.
- **Resize Image**: Enter the width or height (the aspect ratio is kept), or choose 25%, 50% or 75%, and save a smaller copy. The original file is not changed.
- **Copy Image** (<kbd>Cmd</kbd>+<kbd>C</kbd>): Copy the current image, in the rotated orientation, to paste it into another app.
- **Recognize Text**: Read the text in the image with macOS's Vision framework (the same technology as Live Text) and show it so that you can copy it.
- **Set as Desktop Picture**: Use the current image as the desktop picture on all displays.
- **Open With**: Open the current image in another app, such as Preview or Photos, or choose **Finder** to show the file in Finder.

### :tv: Full Screen

In full screen, the image fills the screen and the toolbars are hidden.

- Move the pointer to the bottom edge of the screen to show the bottom toolbar. It hides again a few seconds after the pointer leaves it.
- Click the Thumbnails button in the bottom toolbar, or press <kbd>H</kbd>, to show or hide the thumbnail strip. The image is resized so that it is not hidden behind the thumbnail strip.
- Move the pointer to the top edge of the screen to show the menu bar and the top toolbar.
- The Dock doesn't appear in full screen, so it doesn't cover the bottom toolbar or the thumbnail strip. Use <kbd>Cmd</kbd>+<kbd>Tab</kbd> or Mission Control to switch to other apps.
- Press <kbd>Esc</kbd> to exit full screen.

### :film_projector: Slideshow

- Click the Slideshow button in the bottom toolbar to start a slideshow in full screen. If the image is zoomed in, it first returns to fit to window.
- The slideshow shows the images in the folder in order and starts over from the first image after the last one. You can change the interval in the settings.
- To stop the slideshow, click the Slideshow button again or press <kbd>Esc</kbd>. Full screen also ends.
- During a slideshow, zooming, moving to the previous or next image, the thumbnail strip, moving to the Trash, printing, editing and the commands in the More menu are not available.

### :mag: Comparing Images

- In the thumbnail strip, click the checkbox at the top right of another image's thumbnail. The current image is selected as well, and the two images are shown side by side.
- Select more images to compare up to four at once (four images are shown in two rows). The images are shown from left to right in the same order as the thumbnails. While comparing, clicking a thumbnail also selects or deselects it.
- Zooming and panning one image zooms and pans the others in the same way, so you can compare the same part of each image.
- Zooming stops where every compared image can follow (400% of the actual size of the image that reaches it first, usually the smallest), so the images always show the same zoom. The zoom menu and slider in the bottom toolbar stop there too.
- When you deselect images until only one is left, the comparison ends and that image is shown. Press <kbd>Esc</kbd> to end the comparison and return to the image you were viewing.
- While comparing, moving to the previous or next image, rotating, sharing, printing, moving to the Trash, the slideshow, the Exif information, editing and the commands in the More menu are not available.

### :art: Editing

Click the Edit button in the top toolbar, or press <kbd>Cmd</kbd>+<kbd>E</kbd>, to edit the current image.

- **Crop & Rotate**: Drag the corners, edges or inside of the frame to crop. Choose an aspect ratio (Free, Original, Square, 4:3, 3:2 or 16:9) and switch between portrait and landscape. Rotate, flip and straighten the image.
- **Adjustment**: Click **Auto Enhance** to improve the image automatically, or change the exposure, brightness, contrast, highlights, shadows, vignette, saturation, warmth, tint and sharpness. Double-click a slider to reset it.
- **Filter**: Choose one of nine filters, such as Mono, Noir and Sepia, and change its intensity. The thumbnails show each filter applied to your edited image.
- **Markup**: Draw on the image with the pen or highlighter, choosing the size and one of the preset colors or any color (click the rainbow swatch). Use the eraser to remove a line, Undo to remove the last line, or Clear All Markup.
- **Background**: Keep the people or objects in the photo and blur, remove or replace the background with a color (a preset color or any color). The thumbnails show how each option looks. The subject is found on your Mac with macOS's Vision framework. To keep a removed background transparent, save as PNG, HEIC or TIFF.
- Click **Save as Copy** to save the edited image in JPEG, PNG, HEIC or TIFF. The original file is not changed. Click **Reset** to undo all edits, or **Cancel** (or press <kbd>Esc</kbd>) to stop editing.
- Closing the window or quitting while editing asks whether to discard your edits. While a copy is being saved, Arnuo waits until it's saved before quitting.

### :gear: Settings

Open the settings with <kbd>Cmd</kbd>+<kbd>,</kbd>.

- **Appearance**: Auto (default, follows the system setting), Dark or Light
- **Animation**: How to switch images — None, Slide or Crossfade (default). With Slide, you can also move to the previous or next image with a two-finger swipe on a trackpad
- **Slideshow**: Interval between images (1–30 seconds)
- **Trash**: Ask before moving files to the Trash

## :framed_picture: Supported Formats

_Arnuo_ opens images with the image decoders built into macOS.

| Format | Extensions | Notes |
| :-- | :-- | :-- |
| AVIF | `avif`, `avifs` |  |
| BMP | `bmp`, `dib` |  |
| Camera RAW | `dng`, `cr2`, `cr3`, `crw`, `nef`, `nrw`, `arw`, `srf`, `sr2`, `raf`, `orf`, `rw2`, `rwl`, `pef`, `srw`, `3fr`, `fff`, `iiq` | Canon, Nikon, Sony, Fujifilm, OM System, Panasonic, Leica, Pentax, Hasselblad, Phase One and more |
| GIF | `gif` | Animation |
| HEIC / HEIF | `heic`, `heics`, `heif`, `hif` |  |
| ICNS | `icns` |  |
| ICO | `ico` |  |
| JPEG | `jpg`, `jpeg`, `jfif`, `jpe` |  |
| JPEG 2000 | `jp2`, `j2k`, `jpf`, `jpx`, `j2c` |  |
| JPEG XL | `jxl` |  |
| Photoshop | `psd` |  |
| PNG | `png`, `apng` | Animation (APNG) |
| SVG | `svg` |  |
| TGA | `tga` |  |
| TIFF | `tif`, `tiff` |  |
| WebP | `webp` | Animation |

## :globe_with_meridians: Languages

_Arnuo_ follows the language set in macOS. To use a different language for _Arnuo_ only, choose it in **System Settings** > **General** > **Language & Region** > **Applications**. Quit and reopen _Arnuo_ to apply the change.

| Language | Native Name |
| :-- | :-- |
| English | English |
| Arabic | العربية |
| Chinese (Simplified) | 简体中文 |
| Chinese (Traditional) | 繁體中文 |
| Czech | Čeština |
| Danish | Dansk |
| Dutch | Nederlands |
| Finnish | Suomi |
| French | Français |
| German | Deutsch |
| Greek | Ελληνικά |
| Hebrew | עברית |
| Hindi | हिन्दी |
| Hungarian | Magyar |
| Indonesian | Bahasa Indonesia |
| Italian | Italiano |
| Japanese | 日本語 |
| Korean | 한국어 |
| Malay | Bahasa Melayu |
| Norwegian | Norsk bokmål |
| Polish | Polski |
| Portuguese | Português |
| Romanian | Română |
| Russian | Русский |
| Spanish | Español |
| Swedish | Svenska |
| Thai | ไทย |
| Turkish | Türkçe |
| Ukrainian | Українська |
| Vietnamese | Tiếng Việt |

## :beetle: Reporting Issues

If you find a problem, please [open an issue](https://github.com/sprout2000/arnuo/issues/new?template=bug_report.yml) and include your Arnuo version, macOS version and Mac (Apple silicon or Intel).

If Arnuo crashed, please also attach its crash report:

1. In Finder, choose **Go** > **Go to Folder…** (<kbd>Shift</kbd>+<kbd>Cmd</kbd>+<kbd>G</kbd>) and open `~/Library/Logs/DiagnosticReports`.
2. Attach the newest file whose name starts with `Arnuo` (for example, `Arnuo-2026-12-04-174600.ips`).

## :hammer_and_wrench: Building from Source

Requirements:

- A Mac with Apple silicon (the project builds for Apple silicon only by default)
- Xcode 26 or later

```sh
git clone https://github.com/sprout2000/arnuo.git
cd arnuo
open Arnuo.xcodeproj
```

Select the _Arnuo_ scheme and choose **Product** > **Run** (<kbd>Cmd</kbd>+<kbd>R</kbd>). To run the tests, choose **Product** > **Test** (<kbd>Cmd</kbd>+<kbd>U</kbd>).

You don't need an Apple Developer account: the app is signed to run locally on your Mac. To sign with your own team instead, create `Config/Local.xcconfig` (it is ignored by Git) with these two lines, replacing `YOUR_TEAM_ID` with your team ID:

```
DEVELOPMENT_TEAM = YOUR_TEAM_ID
CODE_SIGN_IDENTITY = Apple Development
```

If you sign with your own team, also change the bundle identifier (`jp.sprout2000.Arnuo`) in the build settings of the _Arnuo_ target, because it is already registered to another team.

## :page_facing_up: License

_Arnuo_ is released under the [MIT License](./LICENSE.md).

## :copyright: Copyright

Copyright (c) 2026-present sprout2000

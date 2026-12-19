# Arnuo Specification

- Version: v0.10.21 (build 20261219.2)
- Repository: https://github.com/sprout2000/arnuo
- This document describes how Arnuo behaves, as taken from the source code of v0.10.21. For a user guide, see the [README](../README.md).
- A Japanese translation is in [SPEC.ja.md](SPEC.ja.md).

---

## 1. Overview

Arnuo is a simple image viewer for macOS.

- It shows the images in the same folder as the opened image, one after another.
- It can zoom, pan, compare up to four images side by side, run a slideshow and show images in full screen.
- It can edit images: crop, adjustments, filters, markup and background. Edits are always saved as a copy; the original file is never changed.
- The on-screen rotation is for display only; it doesn't change the file.
- It watches the open folder and updates the list when images are added, removed, overwritten, renamed or moved, for example in Finder.

## 2. Requirements and Distribution

| Item | Details |
| :-- | :-- |
| macOS | macOS 14 Sonoma or later (Liquid Glass design on macOS 26) |
| Architectures | Apple silicon (arm64) and Intel (x86_64), distributed as separate zip files |
| Distribution | GitHub Releases (`Arnuo-<version>-arm64.zip` / `Arnuo-<version>-x86_64.zip`) |
| Signing | Signed with Developer ID and notarized by Apple |
| Bundle ID | `jp.sprout2000.Arnuo` |
| Languages | 30 languages (section 17) |
| Development | Swift 6, SwiftUI and AppKit; tests use Swift Testing |

## 3. Window and Layout

### 3.1 Window

- **Number of windows:** There is only one window. Opening another image replaces what it shows.
- **Size:**
  - The size on first launch (content area) is 1100 × 760.
  - The minimum size is 960 × 640.
  - The position and size are remembered and restored at the next launch.
- **Restoring the frame:** The saved position and size are adjusted before they're restored:
  - They are fitted to the screen the window overlaps most.
  - If the frame is larger than the screen, it's shrunk to fit; if it's smaller than the minimum size, it's enlarged to the minimum.
  - If it's partly off the screen, it's moved onto the screen.
  - If it was on a display that is no longer connected, it isn't restored.
- **Launch state:** macOS window restoration isn't used, so the app never launches in full screen.
- **Closing:** Closing the window (the close button or Close, ⌘W) quits the app.
- **While editing:** Closing the window or quitting (⌘Q) asks "Discard your edits?" if there are edits. Choosing Keep Editing keeps the window open. While the edited copy is being written, the window isn't closed, and quitting waits for the copy to be saved (if saving fails, Arnuo doesn't quit).
- **While saving:** Quitting while a file from Save As, Resize Image or Save as Copy is being written waits until every one is saved, then quits (asking about edits made meanwhile, as above). If one fails, Arnuo doesn't quit and says so. Meanwhile the window isn't closed (closing it would quit).

### 3.2 Top Toolbar

From left to right:

- **Open:** Opens an image (⌘O).
- **Rotate Right:** Rotates the display 90° clockwise.
- **Share**
- **Print**
- **Edit:** Opens the editor (⌘E).
- **More (…):** Save As, Resize Image, Copy Image, Recognize Text, Set as Desktop Picture and Open With.
- **Move to Trash**

The window title shows the name of the current file. While comparing, it shows the number of selected images ("3 Images Selected"); with no image, it shows "Arnuo".

### 3.3 Bottom Toolbar

- **Left:**
  - Show or hide the thumbnails
  - Slideshow
  - Image information (format, pixel size and file size)
- **Center:** Exif information (ⓘ)
- **Right:**
  - A button that switches between Actual Size and Fit to Window
  - Zoom level (presets 10, 25, 50, 75, 100, 150, 200, 300 and 400%, and Fit to Window)
  - A zoom slider
  - Full Screen
- **Narrow window:** When the window is narrow, the format in the image information is shortened.

### 3.4 Previous and Next Buttons (‹ ›)

- **When they appear:** They appear when the folder has two or more images and the images aren't being compared.
- **Showing:** Moving the pointer over the image shows them on the left and right.
- **Hiding:** They hide 1.5 seconds after the pointer stops or leaves the image. They stay while the pointer is over one of them.
- **Ends and slideshow:** The previous button isn't shown at the first image, nor the next button at the last. Neither is shown during a slideshow.
- **Right-to-left languages:** In Arabic and Hebrew, left and right are swapped.

## 4. Opening Images

### 4.1 How to Open

- **Ways to open:** ⌘O (or Open in the toolbar), double-clicking in Finder, dropping on the Dock icon, and dropping on the window.
- **Recent Items:** Opened files are added to Recent Items.
- **Duplicates:** If a request to open the same file arrives again within 1 second, the second one is ignored.
- **Files that can't be opened:** These files aren't opened, and a warning is shown:
  - Files with an unsupported extension
  - Hidden files
  - Files in iCloud Drive that aren't downloaded to the Mac
  - Files whose content can't be read

### 4.2 What Happens When an Image Is Opened

- **While editing:**
  - The file to open is checked first, and editing ends only if it can be opened.
  - If there are edits, Arnuo asks "Discard your edits?". Choosing Keep Editing opens nothing.
  - If there are no edits, editing ends without asking.
- **While comparing:** The comparison ends and the opened image is shown.

### 4.3 The Folder's Image List

The list includes the files in the opened image's folder that:

- Have a supported extension (not case-sensitive)
- Are regular files (a folder named like "photos.png" isn't included). A symbolic link is included only when an image was opened through it and it points to an image file; other links aren't (checking where they point could stall on a sleeping or offline network disk)
- Aren't hidden
- Are on the Mac (files in iCloud Drive that aren't downloaded aren't included)
- Subfolders aren't searched.

The list is sorted by name in the same order as Finder (natural order, where numbers are compared as numbers).

### 4.4 Folders on Network Volumes

For a folder on a volume outside the Mac, such as a file server:

1. The opened image is shown alone right away.
2. The folder is listed in the background.
3. When the listing is done, the other images are added to the list.

A rotation set while the folder is being listed is kept. If another image is opened meanwhile, the earlier listing isn't used. If the opened image is removed from the list meanwhile (moved to the Trash, or it couldn't be moved there or read), the other images are still shown when the listing is done, starting with the image after it. If it's renamed meanwhile, it's shown under its new name, keeping its rotation.

When moving to another image in such a folder, whether its file is still there is also looked up in the background, so a file server that stops answering doesn't freeze the window until the request times out. One lookup runs at a time; when it's done, the image shown then is checked as usual (missing, not downloaded or unreadable).

When the folder is reread (after a change, or when Arnuo becomes the active app), whether it was renamed or moved is looked up in the background too, together with the listing, as is whether an image that can't be read is still there. So coming back to Arnuo while the file server doesn't answer doesn't freeze the window either.

### 4.5 Checking the Content

- **Listed images:** After opening, Arnuo checks in the background, 20 files at a time, whether each listed file can be read as an image.
  - A file with an image extension whose content can't be read is removed from the list silently.
  - A check counts only for the file it read. A file that later takes a checked image's name (even with the same modification date), or comes back after it was deleted, is checked again.
  - A removed file isn't listed again when the folder is reread. It's listed again when it's overwritten and its modification date changes, when another file replaces it with the same date (e.g. the original restored from a backup; its contents are checked again), or when it's opened again.
- **The image to show:** Before an image is shown, Arnuo checks that it can be read. If it can't, a warning is shown and it's removed from the list. Opening the shown image again (e.g. from the Finder) after it became unreadable does the same.
- **SVG:** An SVG file is identified by `<svg` near the beginning of the file, in UTF-8 or UTF-16.
- **Mislabeled files:** A file whose contents are in another supported format than its extension says (e.g. a PNG named `.svg` or `.jpg`, an animated GIF named `.ico`) is read and shown as the format it holds.

## 5. Display

### 5.1 Zooming

- **Initial size:** The image is fitted to the window, but never larger than actual size (100%). Small images are shown at actual size.
- **Zoom range:** From fitted to the window up to 400% of actual size.
- **Controls:**
  - Each key press zooms by a factor of 1.15.
  - The scroll wheel, a two-finger scroll and pinching on a trackpad also zoom.
  - Zooming moves smoothly, also to a zoom level chosen in the bottom toolbar's menu. The zoom slider follows its knob without animating.
- **Fit to Window:** The 0 key, or a double-click.
- **Actual Size:** The 1 key.
- **Panning:** Drag, or use the arrow keys (hold Shift to pan faster). The image can't be moved too far outside the view.

### 5.2 Loading

- **Loaded size:** Images are loaded scaled down to the screen size. The full resolution is loaded only when zooming in, or when the window moves to a sharper screen (e.g. from an external display to a Retina one) where the scaled-down image would lack detail. The longest side is limited to 16384 pixels. SVG, ICO and ICNS are read with NSImage at their own size.
- **Prefetching:** The images before and after the current one are loaded in the background. Only the current image and its two neighbors (three images) are kept in memory.
- **Camera RAW:** The preview embedded by the camera (if its long side is 1024 pixels or more) is shown first and replaced when the RAW development finishes. The zoom level and position are kept.
- **SVG, ICO and ICNS:**
  - SVG images are redrawn for the current zoom level. While zooming or resizing, the last drawing is stretched, and it's redrawn once the size stops changing. The drawing is at most 64 megapixels (and 16384 pixels on the longest side); zoomed further in, it's stretched.
  - An SVG that can't be read (e.g. broken XML) or whose size can't be read can't be opened: opening it warns, and one in the folder is removed from the list.
  - ICO and ICNS files use the largest image they contain.
- **Exif orientation:** Photos are shown in the orientation recorded in them.

### 5.3 Animated Images

- **Formats:** Animated GIF, APNG and animated WebP are played.
- **Playback:** ImageIO composites the frames of all three. The frames are decoded, and converted to the window's color space, in the background a few frames ahead of the one shown, so playing a large animation doesn't slow the rest of the app. A frame that isn't ready in time is shown as soon as it is. After a pause, playback continues from the frame where it stopped, which stays for the rest of its time first. An image renamed while it plays keeps playing. One on a disk that can be ejected (external, removable or network) is read into memory to play (up to 64 MB; for an image opened through a symbolic link, the file it points to counts), so playing it doesn't keep the disk in use and it can be ejected. It isn't read again when playback resumes after a pause, unless the file changed, and it's let go once another image is shown. Larger ones, and ones on the Mac's own disk, are read from the file as they play.
- **GIF:** A frame shorter than 0.02 seconds (0 or 0.01) is shown for 0.1 seconds; others for their own duration. GIFs repeat forever, whatever loop count the file has.
  - A GIF without a `.gif` extension is played the same way as other GIFs.
- **APNG and WebP:** Frame durations and the loop count follow the file. A frame of 0.01 seconds or less is shown for 0.1 seconds. APNG frames shorter than 0.05 seconds keep their own duration (ImageIO's DelayTime would make them 0.05 seconds, slowing a 30 or 60 fps APNG down).
  - After a pause, playback continues with the plays it has left.
  - Once it has played as many times as the file says, it stays on its last frame and doesn't start over after a pause.
- **Pausing:** Playback stops in these cases and resumes when they end:
  - While hidden under the editor
  - While the window can't be seen (minimized to the Dock, hidden with ⌘H, fully covered by other windows, or on another Space)

### 5.4 On-Screen Rotation

- **Rotating:** Rotate Right turns the display 90° at a time.
- **Remembering:** The rotation is remembered for each image and kept after moving to another image and back, also after opening another image in the same folder. Opening an image in another folder forgets the rotations of the folder left. The file isn't changed.
- **Zoom:** Rotating fits the image to the window again.
- **Output:**
  - Share, Copy Image, Save As, Resize Image, Print, Set as Desktop Picture and Recognize Text use the rotated orientation.
  - After saving over an image with the same name, the saved file is already rotated, so its on-screen rotation is reset and the saved file is shown at once. Turns made while the file was being written are kept.

### 5.5 Moving Between Images

- **Moving:** Moves to the previous or next image. It doesn't wrap from the last image to the first (except in a slideshow).
- **First and last image:** Home and End (fn-← and fn-→ on keyboards without them), or First Image and Last Image in the Image menu, move to the first or last image in the list. They work when zoomed in too, and aren't swapped in right-to-left languages. Not available during a slideshow, while comparing or while editing.
- **Transition:** Chosen in Settings:
  - None
  - Slide: 0.25 seconds. A two-finger swipe on a trackpad also moves between images (not while the next image is still loading).
  - With Reduce Motion on in System Settings, Slide is shown as a crossfade. After a swipe, the slide continues from where the fingers lifted.
  - Crossfade: the default.
- **Holding a key:** When a held key repeats, images are switched without the transition.
- **Missing images:** If the image to move to is missing, it's removed from the list and the next image in the same direction (forward or backward) is shown. A missing first image is skipped forward, and a missing last image backward.

## 6. Folder Watching

Arnuo watches the open folder and updates the list when it changes. While changes keep coming, it waits, then rereads the folder once, 0.3 seconds after things settle. The folder is also reread when Arnuo becomes the active app, since a file overwritten in place doesn't change the folder itself. When the folder is reread or an image in it is opened again after its disk was ejected and inserted, or after the folder was deleted and made again, the folder is watched again (a reread then reads it once more, for changes made before the watching started). The folder is watched before it's listed, so a change made while an image is being opened isn't missed.

| Event | Behavior |
| :-- | :-- |
| An image is added | It's added at its place in name order |
| An image that isn't shown disappears | It's removed from the list silently |
| The shown image disappears | The next image still in the folder (or the last one, if none is left after it) is shown |
| An image is overwritten | The new modification date is noticed, and the image and its thumbnail are made again. A file that replaces it with the same date (e.g. a copy that kept its date) is noticed by its file identifier, and the image, its thumbnail, the image information, the Exif information and the rotated copy for sharing are made again too. Its contents are checked again, like a new file's, so one that can't be read is removed from the list. For an image opened through a symbolic link, the file it points to being replaced is noticed the same way at the next reread. On a network volume, opening the image again notices it before the folder is listed |
| An image is renamed | It's treated as the same image by its file identifier (inode), keeping the display (without reloading it or resetting the zoom and position), rotation and comparison |
| An image is renamed over another, or two names are swapped | The same: each image keeps its rotation and comparison, and the shown image stays shown. The rotation of a file that was replaced is dropped. When a file is kept under a new name and a new file is saved under its name (a backup), the shown name stays |
| The folder is moved | Arnuo follows it to its new location and keeps showing it, also when the move happens while the folder is being reread |
| The folder is moved to the Trash | Treated as deleted, and the list is emptied. Both the home folder's `.Trash` and an external disk's `.Trashes` are recognized |
| The folder is gone or its disk is ejected | The list is emptied at once, without a warning for each image |

## 7. Thumbnails

- **Location and toggling:** A horizontally scrolling strip at the bottom. Shown and hidden with the H key, ⌃G or the button in the bottom toolbar.
- **When it can't be toggled:** During a slideshow, and when there's no image.
- **Making thumbnails:** Thumbnails are made with a long side of 200 pixels. Up to 200 MB of them are kept in memory; beyond that, older ones are dropped automatically.
- **Embedded thumbnails:** A small image embedded in the photo is used if it has the image's shape (within 2%) and its long side is at least 150 pixels (or the image's own size, if smaller). Otherwise the thumbnail is made from the full image (e.g. a 4:3 embedded image with black bars for a 3:2 photo). Camera RAW always uses its embedded image (developing it in full would be too slow). HEIF (including HEIC), AVIF, JPEG XL and Photoshop never do: their thumbnails are always made from the full image (making one from the embedded image often fails for the first three, and Photoshop's is too small).
- **Remaking:** When a file is overwritten and its modification date changes, its thumbnail is made again.
- **Controls:**
  - Clicking a thumbnail shows that image.
  - While comparing, clicking a thumbnail adds it to or removes it from the comparison.
  - The checkbox at the top right of a thumbnail selects the image for comparison.
  - The scroll wheel scrolls the strip sideways.
  - Dragging a thumbnail to another app, such as Finder, Mail or Messages, hands it the image file (for an image listed through a symbolic link, the file it points to). Finder copies it under its own name, also within the same disk; the original isn't moved. Let go over Arnuo's own window, it does nothing (it isn't opened as a file dropped from Finder would be). The image on the canvas can't be dragged out (a drag there pans).

## 8. Comparing

- **Starting:** Selecting another image with the checkbox on its thumbnail starts a comparison. The current image is selected as well.
- **Number and layout:**
  - Two to four images can be compared.
  - Four images are shown 2 × 2; otherwise they're shown in one row.
  - The images are in the same order as the thumbnails.
  - There's a 4 pt gap between the images.
- **Zooming and panning:** Zooming or panning one image zooms or pans the others the same way. When the compared images change, all of them are fitted to the window again.
- **Zoom limit:** The images can be zoomed only as far as all of them can follow: each image's own limit is 400% of its actual size, and the lowest of these applies to all of them, so they always show the same zoom. The keys and the bottom toolbar's zoom level, menu and slider act on the first image (the first one that could be read), and stop at that limit. When an image is taken out of the comparison, the limit is worked out again without it.
- **Ending:**
  - Deselecting images until only one is left ends the comparison and shows that image.
  - Pressing Esc ends the comparison and returns to the image that was shown (or the first compared image, if that one was deselected).
  - If compared images disappear until only one is left, the remaining image is shown.
  - Opening another image also ends the comparison.
- **Not available while comparing:** Moving to the previous or next image, rotating, sharing, printing, Move to Trash, the slideshow, the Exif information, editing and the commands in the More menu.

## 9. Slideshow

- **Starting:** Started with the button in the bottom toolbar. If the image is zoomed in, it's fitted to the window first. Asking for a sheet or panel during that moment (Save As, Open…, Open With › Other…, Resize Image, Move to Trash, Recognize Text) calls off the start, also when chosen from a menu opened during that moment (the start waits while a menu is open), as does any sheet or panel still open when it ends. The button can't be used with fewer than two images, while comparing or while editing.
- **Full screen:** Starting a slideshow enters full screen, and stopping it exits full screen. Exiting full screen also stops the slideshow.
- **Order:** The images in the folder are shown in order, starting over from the first image after the last one.
- **Switching:** The interval is 1–30 seconds (3 seconds by default). Images change with a 0.5-second crossfade, or without one if the next image takes more than 0.5 seconds to load (a late crossfade from the old image would look like a stutter). If the next image is still loading when its time comes (for example on a slow volume, or a large file), the slideshow waits for it. Each image is shown for the full interval from when it appears, however long it took to load.
- **Stopping:** Press the button again or press Esc. It also stops when only one image is left, and when an image is opened (for example from the Finder), also the one shown. It also stops (and leaves full screen) when the image it comes to can't be read, is no longer downloaded from iCloud, or can't be found while its folder isn't watched, so the warnings don't keep appearing. An image that disappeared from the watched folder is skipped without a warning and the slideshow goes on (§5.5).
- **Not available during a slideshow:** Zooming, moving to the previous or next image, the thumbnails, Move to Trash, printing, editing and the commands in the More menu.

## 10. Full Screen

- **Entering and exiting:** ⌃⌘F or the button in the bottom toolbar. Esc exits.
- **On entering:** "Press Esc to exit full screen" is shown for 3 seconds.
- **Zoom level:** When zooming, the zoom level is shown at the bottom center for 1.2 seconds.
- **Toolbars:**
  - The bottom toolbar appears when the pointer reaches the bottom edge of the screen, and hides 2 seconds after the pointer leaves it.
  - The top toolbar and the menu bar appear when the pointer reaches the top edge of the screen.
- **Dock:** The Dock isn't shown in full screen, so it doesn't cover the bottom toolbar or the thumbnails.
- **Image size:** When the thumbnails are shown, the image is resized so it isn't hidden behind them.

## 11. Information

### 11.1 Bottom Toolbar

Shows the format (determined from the content), the pixel size (with the Exif orientation applied) and the file size.

### 11.2 Exif Information (ⓘ)

- **Items:** A popover shows these items, if they're recorded:
  - Camera maker, camera model and lens
  - Date taken (formatted for the system language, with the time as recorded, whatever the time zone; the original date, or the digitized date if there's none)
  - Exposure time
    - Shown as a fraction such as "1/250 s" when it's close to 1/n.
    - Otherwise shown as a decimal such as "0.8 s".
  - F-number, ISO and focal length
    - An F-number or focal length of 0, or a placeholder such as 2147483647 (written when the lens is unknown), isn't shown.
    - F-numbers below 1 are shown with two decimals (f/0.95).
  - Flash (whether it fired)
  - Software
  - Location (latitude and longitude) and altitude
- **Keys while the popover is open:**
  - Esc closes only the popover.
  - The other keys work as usual, such as moving between images (J, K, ←, →) and zooming.
  - In the popover, ⌘C copies the selected values.
  - Showing the thumbnails (H or ⌃G) closes the popover.
- **Moving to another image:** Moving with keys, menu commands, swipes or the thumbnail strip closes the popover.

## 12. File Operations and Export

### 12.1 Save As (⇧⌘S)

- **Formats:** JPEG, PNG, HEIC or TIFF. The JPEG quality is 0.9.
- **Changing Format:** The name's extension is replaced with the chosen format's. Only an image extension is replaced: a name typed without one keeps any dot in it (`Trip.2024` becomes `Trip.2024.png`).
- **Orientation:** The image is saved with the on-screen rotation applied, and the saved file's orientation is set to "up".
- **Metadata:** Exif and GPS information is kept.
- **Transparency:** JPEG can't store transparency, so transparent areas are filled with white.
- **Overwriting:** The image is written to a temporary file and then replaces the destination, so the original isn't damaged if saving fails.
- **Image saved:** The image Save As was chosen for. If it's renamed while the save panel is open, it's found by its file identifier. If it's gone, or another file was saved under its name, Arnuo says the image couldn't be saved, rather than saving another file.

### 12.2 Resize Image

- **Size:** Enter the width or height, or choose 25%, 50% or 75%. The aspect ratio is kept, and the image can't be made larger than the original.
- **Image saved:** The image the panel was opened for is saved, even if the shown image changes while the panel is open. If it's renamed meanwhile, it's found by its file identifier. If it's gone, or another file was saved under its name (also when the old file was kept as a backup under another name), Arnuo says the image couldn't be saved, rather than resizing another file to the size chosen for this one. The same check is made again once a destination is chosen in the save panel.
- **Typed values:** A value typed without pressing Return is used when Save… is clicked.
- **File name:** `name-WIDTHxHEIGHT.ext` is suggested.
- **Saved size:** Exactly the width and height shown in the panel and the file name (a pixel of rounding is made up; an image that decodes to a quite different size is saved as decoded, not squashed or enlarged).

### 12.3 Copy Image (⌘C)

- **What's copied:** The image in the rotated orientation is put on the clipboard, with its long side limited to 8192 pixels.
- **When not rotated:** A reference to the file is put on the clipboard as well.
- **Keyboard layouts:** ⌘C is recognized by the position of the C key, so it works with any keyboard layout.

### 12.4 Share

- **What's shared:** If the image isn't rotated, the original file is shared.
- **When rotated:**
  - A rotated copy is made in the background and shared instead. Making it starts 0.4 seconds after rotating.
  - The copy's format: for JPEG, HEIC, HEIF and TIFF, only the orientation (EXIF) is rewritten, with no quality loss. Other formats, including SVG, are written as a rotated PNG. The format is judged by the contents, and the copy is named for it (a HEIC named `.jpg` is shared as `.heic`).
  - When moving to another image, the copy is no longer shared, and it's removed 10 minutes later (a share such as AirDrop may still be reading it). Coming back to the image in the same orientation within that time uses the copy again right away. It's then checked in the background: if the copy is gone or the image was rewritten meanwhile (even in place with its date set back), a new copy is made (an out-of-date copy stays on disk until its time is up). At most five such copies are kept; past that, the oldest is removed early. Any copies left are removed at the next launch (only those of Arnuo processes no longer running, so another Arnuo running at the same time, such as a test run or a development build, keeps its own).
  - When the image is overwritten, the copy is made again (also when the new file kept the old one's date).

### 12.5 Set as Desktop Picture

- **Displays:** The picture is set on all displays, keeping each display's own scaling (such as Fit to Screen) and fill color.
- **File used:** A copy with a new name is made each time in the app's own folder.
  - JPEG, PNG, HEIC, HEIF and TIFF images that aren't rotated are copied as they are.
  - Other images (including rotated ones) are converted to HEIC.
  - Only the five newest copies are kept.
  - A very long image name is shortened in the copy's name, so it stays within the 255-byte file name limit.

### 12.6 Recognize Text (⇧⌘T)

- **Recognition:** Text is recognized on the Mac with macOS's Vision framework (the same technology as Live Text), in the rotated orientation.
- **Image size:** The long side is limited to 4096 pixels.
- **Transparency:** An image with transparent areas is read over white, so dark text on a transparent background is found. If nothing is found, it's read again over black (for light text).
- **Languages:** The system languages, plus Japanese, English, Chinese (Simplified and Traditional) and Korean, are combined with automatic language detection.
- **Result:** The recognized text is shown in a sheet, where it can be selected, corrected and copied.
  - Deleting all of the text keeps the editor; "No text was found in this image." is shown only when nothing was recognized.
  - Return starts a new line in the text. Done and Esc close the sheet.

### 12.7 Open With

- **Apps:** Lists the apps that can open the current image, with the default app first and Arnuo itself left out.
- **Finder:** Choosing Finder shows the file in Finder.
- **Other…:** Chooses any app to open the image with. The image shown when Other… was chosen is opened, following a rename made while the app is being chosen; if it was deleted (or its name now holds another file) meanwhile, nothing is opened.
- **Updating:** The list of apps is kept for only 5 seconds, so installing apps or changing the default app is reflected right away.

### 12.8 Print (⌘P)

Prints the image in the rotated orientation, with its long side limited to 8192 pixels. Not available while comparing or editing, or during a slideshow.

### 12.9 Move to Trash (⌘Delete)

- **Confirmation:** By default, Arnuo asks before moving a file to the Trash. This can be turned off in Settings.
- **Holding the key:** Holding ⌘Delete moves only one image per press; key repeats are ignored.
- **After moving:** A sound plays (if "Play user interface sound effects" is on in System Settings) and the next image is shown (or the previous one, if it was the last).
- **Folder just moved:** If the folder was renamed or moved and Arnuo hasn't followed it yet, the image is moved to the Trash from the folder's new location.
- **Replaced while confirming:** If another file takes the image's name while the confirmation is shown (e.g. another app saves over it), that file isn't moved. It's shown, and Arnuo asks again for it. This is checked on the disk, also before the folder is reread.
- **Not available:** During a slideshow, while comparing and while editing.
- **Undo (⌘Z):** Edit > Undo puts the image back where it was, as Finder's Put Back does, and shows it (in another folder, by opening it). If the open folder was renamed or moved since, the image goes back into it where it is now (on the same disk: a folder elsewhere isn't taken for it), and Redo moves it to the Trash from there. Images moved one after another come back in the reverse order. Redo (⇧⌘Z) moves it to the Trash again, without asking; like Move to Trash, not during a slideshow, while comparing or while a sheet is shown (it beeps, and Redo stays available for afterwards). While editing, Undo and Redo apply to the markup instead (§13), and both are left for afterwards. While a slideshow, a comparison or a sheet is under way, the image is put back but not shown (listed if it's in the open folder; an image from another folder is only put back). Nothing is changed, and a warning is shown, if it's no longer in the Trash or another item has taken its name; Redo does nothing if the file at its name is no longer the same one.

## 13. Editing

Editing starts with ⌘E or Edit in the toolbar. It can't start when there's no image, while comparing or during a slideshow.

### 13.1 Editor Layout

- **Top bar:**
  - Reset on the left.
  - The tabs in the center. When the window is narrow, the tabs show icons only, and the tab's name appears when the pointer is over its icon.
  - Cancel and Save as Copy… on the right.
- **Preview:** Made with a long side of 2048 pixels (also for GIF, SVG, ICO and ICNS).
  - While a slider keeps moving, a new render doesn't start until the previous one finishes.
  - Transparent areas are shown with a checkerboard.
- **Side panel:** 300 pt wide, and scrolls.

### 13.2 Crop & Rotate

- **Crop frame:** Drag the corners, edges or inside of the frame to resize or move it.
  - When an aspect ratio is chosen, only the corners can be dragged.
  - The smallest frame is 5% of the image.
- **Aspect ratio:** Free, Original, Square, 4:3, 3:2 or 16:9. Portrait and landscape can be switched for 4:3, 3:2 and 16:9. Original follows the image's own orientation (a portrait image is cropped in portrait). The ratio is worked out from the original's size, so the saved copy has it exactly, also for very wide or tall images and after the frame is moved (the crop's size and position are each rounded to whole pixels).
- **Rotating and flipping:**
  - Rotate left or right by 90°.
  - Flip horizontally or vertically. Even when the image is flipped, it turns in the direction of the button pressed.
- **Straightening:**
  - From −45° to 45°. The image is enlarged and cropped so no empty corners show.
  - Flipping negates the straightening angle (5° becomes −5°).
  - Markup strokes turn with the image when the angle changes, so they stay on the same part of it.
- **After rotating:** The crop frame returns to the whole image (fitted to the aspect ratio, if one is chosen). Markup strokes rotate and flip with the image.

### 13.3 Adjustment

- **Auto Enhance:** Analyzes the image and adjusts it automatically.
- **Sliders:** Double-click a slider to reset it to 0.
  - Exposure, Brightness, Contrast, Highlights, Shadows: −100 to 100
  - Vignette: 0 to 100
  - Saturation, Warmth, Tint, Sharpness: −100 to 100

### 13.4 Filter

- **Filters:** Original, Mono, Tonal, Noir, Fade, Chrome, Process, Transfer, Instant and Sepia (nine filters besides Original).
- **Intensity:** 0 to 100%.
- **Thumbnails:** Each filter is shown as a thumbnail, made from the current edits (everything except the filter).

### 13.5 Markup

- **Tools:** Pen, Highlighter and Eraser. The highlighter is semi-transparent and multiplies with the photo, in the editor as in the saved copy.
- **Colors in the saved copy:** The colors are sRGB, and keep their look in photos in other color spaces (such as Display P3).
- **Size:** 10 steps from 1 to 10 (4 by default).
- **Colors:** Nine presets (black, white, gray, red, orange, yellow, green, blue and purple). The rainbow swatch opens the Colors panel to choose any color. The Colors panel closes when drawing starts.
- **Erasing and undoing:** The eraser removes each stroke it touches. Undo (also Edit > Undo, ⌘Z) removes the last stroke, and Clear All Markup removes all of them. Markup has no Redo: Edit > Redo is unavailable while editing.
- **Pointer and interruptions:**
  - The pointer is a crosshair over the image, and returns to normal when the editor closes.
  - If a drag is interrupted, the stroke ends there and isn't joined to the next one.

### 13.6 Background

- **Options:** As Is, Blur, Remove or Replace (with a color).
  - The blur strength is 0 to 100.
  - The replacement color can be a preset or any color.
- **Finding the subject:** People and objects (the subject) are found on the Mac with macOS's Vision framework. If no subject is found, Arnuo says so, and the background is saved unchanged, as the preview shows it. While the subject is still being found for a background change, Save as Copy is disabled.
- **Keeping transparency:** To keep a removed background transparent, save as PNG, HEIC or TIFF.

### 13.7 Order of Processing

1. Background
2. Rotation
3. Flipping
4. Straightening
5. Auto Enhance
6. Cropping
7. Color adjustments
8. Sharpness
9. Filter
10. Vignette
11. Markup

### 13.8 Saving

- **Saving:** Save as Copy… applies the same edits to the full-resolution image and saves it. As with Save As, the formats are JPEG, PNG, HEIC and TIFF, and Exif information is kept. The original's format is suggested (PNG when the background is removed), even if the original was moved to the Trash or deleted while editing.
- **Background when saving:** People and objects are found again in the full-resolution image. If none are found there, those found in the preview are used.
- **Bit depth:** Images with more than 8 bits per channel (16-bit PNG and TIFF) are saved with 16 bits per channel in PNG and TIFF, also by Save As.
- **Auto Enhance analysis:** When saving, the image is analyzed again at full resolution.
- **Destination:** The original file's folder is suggested. If the original was moved to the Trash while editing, the folder it was opened from is suggested; if it was opened from the Trash, Pictures (`~/Pictures`) is suggested.
- **The original file:**
  - When editing starts, the original file is kept open.
  - A copy can still be saved if the original is renamed, moved or deleted while editing.
  - Before the disk with the original is ejected, its content is saved aside and the disk is released. For an original on a disk that can be ejected (external or network), the copy is made in the background once the image for editing has loaded (so it doesn't slow that down), so the eject doesn't wait for it (unless the file changed since). If the file changed in the last 10 seconds, the copy waits until then: some disks keep modification times only to the second or two, so a change soon after couldn't be told apart. An eject while that copy is still being made waits for it to finish and uses it. When editing ends, a copy still being made stops, so it doesn't keep the disk in use. If it can't be saved aside (e.g. the startup disk is full), the disk isn't ejected, so the edits can still be saved. These copies are removed when editing ends; any left by quitting while editing are removed at the next launch (as for shared copies, only those of Arnuo processes no longer running).
  - While the edited copy is being saved, the disk with the original isn't ejected: macOS says the disk is in use. It can be ejected once saving ends. For an image opened through a symbolic link, this also holds for the disk with the link.
- **Ending:**
  - Cancel and Esc ask "Discard your edits?" if there are edits.
  - Once the copy is saved, the editor closes onto the image list as it is. If the list was emptied while editing (e.g. the original's disk was ejected), the window shows no image.
  - Reset undoes all edits.

## 14. Settings (⌘,)

Shown as a sheet on the image window. Not available while another sheet is shown.

| Setting | Details | Default |
| :-- | :-- | :-- |
| Appearance | Auto (follows the system), Dark or Light. Also in the View menu | Auto |
| Animation when switching images | None, Slide or Crossfade | Crossfade |
| Slideshow interval | 1–30 seconds | 3 seconds |
| Trash | Ask before moving files to the Trash | On |

## 15. Keyboard and Mouse

### 15.1 Keyboard

| Key | Function |
| :-- | :-- |
| J, ⌃N, ⌘→ | Next image |
| K, ⌃P, ⌘← | Previous image |
| Home (fn-←) | First image |
| End (fn-→) | Last image |
| ←, → | Previous or next image when fitted to the window (also while Fit to Window is animating back to it); pan when zoomed in |
| ↑, ↓ | Pan when zoomed in (hold Shift to pan faster) |
| +, I | Zoom in |
| −, O | Zoom out |
| 0 | Fit to window |
| 1 | Actual size |
| H, ⌃G | Show or hide the thumbnails |
| ⌘O | Open |
| ⌘E | Edit |
| ⌘C | Copy Image |
| ⇧⌘S | Save As |
| ⇧⌘T | Recognize Text |
| ⌘P | Print |
| ⌘Delete | Move to Trash |
| ⌘Z | Undo Move to Trash (put the image back) |
| ⌘, | Settings |
| ⌘W | Close the window (quits the app) |
| ⌃⌘F | Enter or exit full screen |
| Esc | End the comparison, stop the slideshow, or exit full screen (in this order). Holding it down doesn't repeat, so each press ends one thing |

- **Keyboard layouts:** Letter shortcuts are also recognized by key position, so they work with layouts such as Russian and Arabic. 0 and 1 in the number row always go by key position, so they work with layouts that type a symbol there (such as French and Czech).
- **Right-to-left languages:** ← and → are swapped.
- **When keys are ignored:** The image keys don't work:
  - While typing text
  - While a panel or sheet, such as Settings, is open (the image commands in the menu bar, such as ⌃N, ⌘E and ⌘O, are disabled too)
  - While editing (the editor's keys take priority)

### 15.2 Mouse and Trackpad

| Action | Function |
| :-- | :-- |
| Drag | Pan |
| Scroll wheel, two-finger scroll, pinch | Zoom in or out |
| Two-finger swipe left or right | Previous or next image (when the transition is Slide) |
| Double-click | Fit to window |
| Scroll wheel over the thumbnails | Scroll the thumbnails sideways |
| Drag a thumbnail to another app | Hand it the image file (Finder copies it) |

## 16. Supported Formats

Images are read with the decoders built into macOS (ImageIO and NSImage).

| Format | Extensions | Notes |
| :-- | :-- | :-- |
| AVIF | `avif`, `avifs` | |
| BMP | `bmp`, `dib` | |
| Camera RAW | `dng`, `cr2`, `cr3`, `crw`, `nef`, `nrw`, `arw`, `srf`, `sr2`, `raf`, `orf`, `rw2`, `rwl`, `pef`, `srw`, `3fr`, `fff`, `iiq` | The embedded preview is shown first. Other RAW formats aren't offered in Open With or the Open dialog |
| GIF | `gif` | Animation |
| HEIC / HEIF | `heic`, `heics`, `heif`, `hif` | The primary image is used, also when the file stores other images before it |
| ICNS | `icns` | The largest image is used |
| ICO | `ico` | The largest image is used |
| JPEG | `jpg`, `jpeg`, `jfif`, `jpe` | |
| JPEG 2000 | `jp2`, `j2k`, `jpf`, `jpx`, `j2c` | |
| JPEG XL | `jxl` | |
| Photoshop | `psd` | |
| PNG | `png`, `apng` | Animation (APNG) |
| SVG | `svg` | Redrawn for the zoom level. Compressed SVG (`svgz`) isn't supported and is greyed out in the Open dialog |
| TGA | `tga` | |
| TIFF | `tif`, `tiff` | |
| WebP | `webp` | Animation |

Images can be saved as JPEG, PNG, HEIC and TIFF.

## 17. Languages

- **Choosing the language:** Arnuo follows the language set in macOS. To use a different language for Arnuo only, choose it in System Settings > General > Language & Region > Applications.
- **Languages (30):** English, Arabic, Chinese (Simplified), Chinese (Traditional), Czech, Danish, Dutch, Finnish, French, German, Greek, Hebrew, Hindi, Hungarian, Indonesian, Italian, Japanese, Korean, Malay, Norwegian Bokmål, Polish, Portuguese, Romanian, Russian, Spanish, Swedish, Thai, Turkish, Ukrainian and Vietnamese.
- **Right-to-left languages:** In Arabic and Hebrew, left and right on the screen and the arrow keys are swapped.
- **VoiceOver and Voice Control:** The shown image (each image while comparing) is read as an image with its file name, and the new name is read when the image changes or is renamed. Thumbnails are buttons named after their files, with the shown image marked as selected; each comparison checkbox is read with its file name. The previous and next buttons aren't offered while they're hidden (at the first or last image, or during a slideshow). The zoom slider is read with the zoom level as the toolbar shows it, and the bottom bar's dimensions and file size with their names. The editor's sliders, and the slideshow interval in Settings, are read with their names and values as shown. The chosen aspect ratio is marked as selected, and the markup and background color buttons are read by their color names, with the chosen one marked as selected. Purely decorative icons (the empty window's picture) aren't read, and the editor's warning icon is read as “This file can’t be opened”.

## 18. Key Values

| Item | Value |
| :-- | :-- |
| Window size on first launch / minimum size | 1100 × 760 / 960 × 640 |
| Maximum zoom | 400% of actual size |
| Zoom step for keys | × 1.15 |
| Longest side for display | 16384 pixels |
| Images kept loaded | The current image and its neighbors (3 in total) |
| Thumbnail long side / memory limit | 200 pixels / 200 MB |
| Smallest long side of a RAW embedded preview that is used | 1024 pixels |
| Editor preview long side | 2048 pixels |
| Smallest crop frame | 5% of the image |
| JPEG quality | 0.9 |
| Images to compare | 2–4 |
| Slideshow interval | 1–30 seconds (3 by default), with a 0.5-second crossfade |
| Slide transition | 0.25 seconds |
| Wait before rereading the folder | 0.3 seconds |
| Wait before making the rotated copy for sharing | 0.4 seconds |
| Previous and next buttons hide after | 1.5 seconds |
| Full screen bottom toolbar hides after | 2 seconds |
| Desktop picture copies kept | 5 |
| Open With app list kept for | 5 seconds |

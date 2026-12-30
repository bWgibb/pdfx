# pdfx

A keyboard-first PDF reader and markup editor for macOS, made for reading and marking up engineering drawings.

![pdfx showing a floor plan with two callouts](docs/screenshots/callouts.png)

pdfx began as one engineer's own tool, so its defaults are opinionated: whole pages at Fit Page, single-letter tools, red 2 pt markups, and callouts that edit like Bluebeam's. It needs macOS 14 or later. There is no ready-made download yet; [build it](#build-and-install) with Apple's command line tools. It is free under the [MIT License](LICENSE).

## Opening PDFs

Select one or more PDFs in Finder or the ⌘O panel, or drop them on the window. The tab bar appears with the second document. Reopening the same path selects its tab. Each tab keeps its own view, undo history and edits. A dot marks unsaved changes.

pdfx opens with the tabs from last time, including splits, each at its last page, zoom and scroll position. Tabs load when you first show them. Turn this off with Settings → Reopen last tabs at launch. Closing the last tab leaves the window open and empty; ⌘Q quits. If you quit with no PDF open, the next launch starts empty. A PDF opened again later starts at the page you last read; pdfx remembers the last 300 PDFs. A sandboxed build, such as the Xcode project's, doesn't reopen tabs, because macOS ends its access to the files when it quits.

Every PDF opens one page at a time at Fit Page, with the whole page in view. Settings → Default zoom can change that to Fit Width or Actual Size. Choose View → Continuous Scrolling to see adjacent pages, or View → Single Page to switch back.

## Attach the open PDF to an email

Drag a tab's file name into an email to attach the PDF, as you would from Finder. The PDF icon at the left end of the toolbar drags the same way, so it also works with one PDF open and no tab bar. In a split tab, each name drags its own file. Dropping on a folder makes a copy, and the original stays where it is.

Unsaved changes are saved to the original file before the drag starts, as ⌘S does. If the save fails, nothing is dragged and pdfx shows why. A PDF with redactions that are marked but not applied can't be dragged, because its file still has the original content. Choose Apply & Save Copy first, then drag the new copy.

## Print

File → Print… (⌘P) opens the Mac's print panel for the active PDF. Markups print whether or not they are saved, and printing never saves or changes the file. Temporary Fade marks don't print.

Each page prints on its own sheet, centred. A page larger than the printable area shrinks to fit, and a wide page turns sideways when that prints it larger. Smaller pages print at actual size. The panel's scaling applies on top of that, so 100% means the fitted size.

If redactions or whiteouts are marked but not applied, the printed pages are the same image-only pages that Apply & Save Copy writes. The panel can also save a PDF, and this keeps the covered content out of it. The marks stay pending in the open PDF. A protected PDF that forbids printing shows a message instead.

## Using the keyboard

| Keys | Action |
| --- | --- |
| ⌘O, ⌘S, ⇧⌘S, ⇧⌘E | Open, save, save as, export a flattened copy |
| ⌘P | Print |
| ⌥⌘E | Export comments to CSV |
| ⌘W | Close current tab or the active side of a split. After the last PDF, the window stays open and empty |
| ⇧⌘] / ⇧⌘[ | Next / previous tab |
| J / K, ⌘↓ / ⌘↑ | Next / previous page |
| → / ← | Next / previous page in Single Page view; scroll sideways in Continuous Scrolling |
| G or ⌥⌘G, then Return | Jump to a page |
| ⌘F or /, then Return | Find text |
| ⌘G / ⇧⌘G | Next / previous match |
| ⌘[ / ⌘] | Back / forward after a jump |
| Z or ⌘2 | Fit the entire page and keep it fitted through single-page navigation and resizing |
| ⌘0 / ⌘1 | Fit width / actual size (100%) |
| ⇧ + vertical scroll | Scroll sideways |
| + / −, pinch, ⌘ + vertical scroll | Zoom (scroll up to zoom in at the pointer) |
| ⌘B or B | Show or hide the sidebar (thumbnails, outline, comments or search results) |
| V / P / M | Select text and markups / pan / select markup with the inspector |
| H / T / C | Highlight / text box / callout |
| R / U / L / A / D | Rectangle / cloud / line / arrow / pen |
| X / W | Black redaction / whiteout |
| F | Toggle Fade on the active tab |
| Hold Space and drag, or middle-drag | Pan temporarily |
| Delete or ⌦, ⌘Z, ⇧⌘Z | Delete selected markup, undo, redo |
| Escape | Leave a search or page field, cancel a drawing, or return to text selection |

## Find text, and go back

⌘F finds text. The sidebar's fourth tab lists every match by page with the words around it, and every match on the visible pages is highlighted, with the current one in orange. Click a row to go to it. Clearing the search returns the sidebar to the tab it showed before.

Search also reads scans and drawings whose text is only a picture or drawn lines. The first search in such a PDF reads its pages with macOS's own text recognition, starting from the page on screen, and shows its progress above the list. On an M4 Pro this takes about half a second for a Letter page and three seconds for a dense 36 × 24 in sheet. Text that reads upward is included. The text of each page is kept on the Mac, so later searches are quick. Recognition can misread small or faint tags, so no match in a scan is not proof that the tag isn't there. Matches in scans can't be selected or copied as text.

The back arrow in the toolbar, or ⌘[, returns to where you were before following a link or jumping through the outline, thumbnails, comments, search or Go to Page. ⌘] goes forward again. Both restore the zoom and scroll position.

## Compare two drawings

Open one revision and choose File → Compare with File…, or right-click the tab of the other revision and choose Compare with "current file". A split tab has Compare Sides. A new tab shows the two laid over each other: red is only in the old drawing, green is only in the new one, and black is in both. The outline lists each page with its number of changed areas. The file saved longer ago is taken as the old one; Swap Old and New reverses that.

pdfx lines up sheets that were plotted with a small offset, and scales a sheet replotted at another size with the same proportions. It doesn't correct for rotation or skew, so a crooked scan shows differences everywhere. When the page counts differ, it pairs the sheets that look most alike and lists added and removed pages. It compares the files as saved, without markups. The overlay stays sharp at any zoom and its text can be searched. It is temporary until you save it with ⌘S, and one you have marked up can't be dragged into an email before that. Protected PDFs can't be compared.

## Split view

Show two PDFs side by side, as in Chrome's split view. Right-click another tab and choose Split View with "current file". The current PDF stays on the left and the other opens on the right. The pair then shows as one tab. Click any other tab to see it alone, and click the pair to bring both sides back.

To read two pages of the same PDF at once, right-click its tab and choose Split View with Second Copy, or use View → Split View with Second Copy when only one PDF is open. Both sides show the same open document, not a second copy of the file. A markup made on either side appears on both, the two sides share one undo history and one unsaved-changes dot, and ⌘S saves once. Each side keeps its own page, zoom and scroll position.

Click a side to make it active. A blue line marks it. The toolbar, sidebar, menus and keyboard act on the active side. The wheel and a pinch work on whichever side is under the pointer, without changing the active side. Drag the divider to resize the two sides. Double-click it for equal halves. pdfx remembers where you left it.

Right-click the merged tab for these options:

- Reverse Sides
- Scroll and Zoom Together, which is off by default. With it on, scrolling, zooming and page turns on either side move the other by the same amount. Two sides on different pages keep their distance: page 3 beside page 40 stays 37 pages apart.
- Separate Sides, which returns both PDFs to ordinary tabs. A second copy of one PDF closes, and the active side's page and zoom stay.
- Close Left Side and Close Right Side

⌘W closes the active side, as in Chrome. Each side of the merged tab also has its own close button. Deleting, inserting or moving pages on one side of a single PDF leaves the other side on the page it was showing.

## Text boxes and callouts

Use **T** to click and type on the page or drag to choose the width. Text wraps and the box grows vertically. **Return** finishes, **Shift-Return** adds a line, and **Escape** cancels. Double-click existing text to edit. Use the font and point-size menus above the drawing bar. The default is Avenir Next Medium at 16 pt. The menu also offers IBM Plex Sans and IBM Plex Serif in regular and bold. pdfx includes those fonts under the SIL Open Font License, so they work on any Mac.

With **C**, drag from the arrow tip to the text location and type. Short labels fit their text. Longer comments wrap at 220 pt by default. The border, text and arrow share the text colour. The arrow starts at the midpoint of the box side nearest its tip.

Click a callout or text box with **V** or **M** to select it. Handles appear around the box, plus a round handle on a callout's arrow tip, as in Bluebeam:

- Drag the box to move it. The arrow tip stays on its target.
- Drag the arrow line to move the whole callout, tip included.
- Drag the round handle to move only the arrow tip.
- Drag a side or corner handle to resize the box. The opposite side or corner stays put, the text rewraps, and the box never gets shorter than its text.

Each change is one undo step. Delete removes the selected callout with its arrow. Click elsewhere to clear the selection. With **M** the inspector also changes the width, font and colour. Editing the text later fits the height to the text again. The box stays on the page and leaves room for its arrow when space permits. The white background covers any drawing beneath it. The editable PDF contains a FreeText annotation and a Line annotation paired by name in pdfx. Other readers may treat them separately.

## Selecting, moving and deleting markups

With **V**, the default tool, click any markup to select it: rectangles, ellipses, lines, arrows, pen strokes, highlights, text boxes and callouts, and markups made in other apps such as Bluebeam clouds and sticky notes. A dashed outline shows the selection. Drag it to move it, press **Delete** (or **⌦**) to remove it, and click empty page to clear it. Each move or delete is one undo step. Unfilled rectangles and ellipses respond on their outline and pen strokes on their line, so text inside them stays selectable. A click on highlighted text selects the highlight.

**M** does the same and docks the inspector on the right for colour, fill, opacity, line width and author. The inspector stays docked for as long as M is active, so selecting a markup never resizes the page under the pointer. With M a click anywhere inside an unfilled shape selects it. **V** and **M** keep the selection when you switch between them; other tools and Escape clear it.

Clouds and polylines from other apps can be selected and deleted but not dragged: they store their corner points on the page, and other readers redraw them from those points. Underline, strikeout and squiggly marks stay with their text the same way. Protected PDFs open read-only, so their markups cannot be selected.

**U** draws a revision cloud. Drag it like a rectangle. It is saved as a rectangle with the PDF standard's cloudy border and a drawn appearance. It can be moved, restyled and deleted like other shapes, and it is never filled.

## Pages

Click a thumbnail to turn to its page. **⌘-click** adds or removes pages from the selection and **Shift-click** selects a range, without turning the page.

Drag thumbnails to reorder pages. A line in the accent colour shows where they will land, and the list scrolls when you hold the pointer at its top or bottom edge. Several selected pages move together in their current order. **Escape** cancels a drag, and dropping outside the list does nothing.

Right-click (or Control-click) a thumbnail for page actions. They apply to all selected pages when you click inside the selection, otherwise to that page alone:

- Rotate Left and Rotate Right
- Duplicate; Insert Blank Page After, which matches that page's size; and Insert Pages from File…, which adds every page of one or more PDFs
- Extract… saves copies of the pages, with their markups, to a new PDF and leaves the open document unchanged. If a page has a pending redaction or whiteout, the extracted file is an image-only copy with the marks applied, the same as saving.
- Delete, which is unavailable when every page is selected
- Select All Pages

Each action and each drag is one undo step, and markups and pending redactions stay with their pages. Save writes the new order. Page actions are unavailable in protected PDFs, and a protected PDF's pages can't be inserted into another, because saving would strip the protection. Moving, deleting and inserting pages keeps every thumbnail already drawn. Only rotated, duplicated and newly inserted pages are drawn again.

## Comments

The sidebar's third tab lists every markup in the document by page: callouts, text boxes, shapes, pen strokes, highlights, and notes or other markups made in other apps. Each row shows the type, text, author and date. Click a row to turn to that page and select the markup. Links, form fields and pending redactions are not listed. A pdfx callout is saved as a text box plus a separate arrow, and the list shows the pair once.

Export… in the tab, or File → Export Comments… (⌥⌘E), writes a CSV file with one row per markup: page, page label, type, author, date, comment and colour (the RGB stored in the PDF). It is UTF-8 with a byte order mark so Excel keeps accented text; Python reads it with `encoding="utf-8-sig"`.

pdfx saves markups as standard PDF annotations, with the text in each annotation's comment field and a drawn appearance, so Acrobat, Bluebeam, Preview and PDF libraries such as pypdf list them too. New markups carry the name in the markup inspector, or the Mac account's full name when that is blank.

## Black redaction and whiteout

Drag **X** over content for black, or **W** for white. Both always create pending marks even when Fade is enabled. Review every area, including the edges. Use **⌘Z** or **M** and Delete to remove a mark. Until you apply the marks the original content is still readable, searchable and copyable.

Choose **Apply & Save Copy…** or **⌘S** and choose a separate destination. All PDF save paths apply pending removals. The new PDF replaces the current tab, preserving the original file. It contains only opaque rendered page images with the selected pixels replaced. All pages lose selectable text, links, forms, signature functionality, layers and editable annotations. This also applies to unmarked pages. Large drawings may take time to convert. The renderer targets 216 dpi with a 12,000-pixel limit on the longest side. It processes each page in strips. Review the exported copy before sharing it. Any visible information outside your marks remains.

## Drawing

Press **F** or click **Fade** to make new boxes, lines, arrows, ink, highlights and notes temporary. The active tool stays selected. Press **F** again to resume normal editing. The timer sets each mark’s lifetime from 0.5 to 30 seconds including a short fade. The default is two seconds after release or completion of a note. Switching tabs or turning a page in Single Page view clears temporary marks. Temporary marks stay out of the PDF, exports and undo history.

The drawing bar's colour swatch and line sample set the defaults for new marks across tools and documents. The default is red at 2 pt. The highlighter uses the shared colour with transparent coverage. Line weight applies to strokes. The markup inspector edits individual saved annotations.

In Single Page view, the wheel and trackpad scroll as PDFKit does. A mouse helper can make each wheel notch turn exactly one page; see [One page per wheel notch](#one-page-per-wheel-notch).

Drag the right edge of the sidebar to resize it. Double-click the divider to reset its width. The sidebar remembers its width across launches.

Single-key shortcuts work while the reader has focus. Click the page to return focus. Use M and click an annotation to edit its style or note. Selecting text and pressing H highlights it. With **H**, a drag that starts on selectable text highlights that text. A drag that starts anywhere else, such as a scanned or CAD drawing with no text layer, highlights the dragged rectangle. Hold Shift to highlight a rectangle over text.

## File handling and limits

- Saving stages a PDF in a private replacement directory and reopens it to check the page count and final page before replacement. Use Save As for a separate editable copy. Flattening produces a separate PDF and leaves unsaved edits in the original window.
- Password-protected files prompt locally. Encrypted files open for reading only. The app does not remove encryption.
- Filling in a form counts as an edit: it marks the tab unsaved, can be undone, and is saved before a drag to an email. That includes fields on pages you insert.
- Saving over a digitally signed PDF breaks its signature, so pdfx asks first and offers to save a copy. An edited signed PDF can't be dragged to an email until it is saved as a copy.
- When another program or Google Drive replaces an open file, pdfx shows the new version within a few seconds, at the same page and zoom. If markups on the old version aren't in the new one, a bar offers to add them back. If the tab has unsaved edits, nothing changes until you choose: bring your markups over, save a copy, or discard them. Bringing them over also applies your moves, restyles and deletions of markups the file already had. If you close that bar, ⌘S brings it back.
- Unsaved edits are copied to `~/Library/Application Support/pdfx/Recovery` when you pause for three seconds or switch to another app. A PDF that is slow to write waits for a longer pause. After a crash, the next launch opens the latest copy as unsaved changes and says so; edits made after that copy are lost. The copy is deleted once the edits are saved, undone or discarded. Protected PDFs aren't copied.
- Search retains the first 1,000 matches and shows a plus sign at the limit. Narrow the search to find later matches. Undo history is limited to 80 operations per document.
- No background service or hosted processing. Text recognition runs on the Mac, only when you search. The text it finds is kept in `~/Library/Caches/pdfx/ScanText`. At launch, pdfx deletes text read more than 120 days ago. Thumbnails follow each page’s aspect ratio and resize live with the divider. Visible previews use PDFKit with a 24 MiB cache cost limit. Markup edits, undo and redo invalidate only the affected page, and page moves, deletions and insertions reuse the previews already drawn. Opening transfers each loaded document to the main thread once. Large saves, removal copies and flattened exports run synchronously. The app repairs known PDFKit font stream and FreeText output defects in the staged file using Foundation. The integration suite uses qpdf and Poppler to inspect synthetic test files independently of PDFKit.

## Build and install

You need a Mac with macOS 14 or later and Apple's command line tools (`xcode-select --install`) with Swift 6. It is tested with the macOS 26.5 SDK on Apple silicon. From the project folder:

```sh
scripts/build.sh install
```

This compiles the app with swiftc, signs it locally, puts it at `~/Applications/pdfx.app` and offers it to macOS as an alternate PDF app. An older copy there moves to `.build/native`. Quit pdfx before you install a new build. `scripts/build.sh build` stops at `.build/native/pdfx.app`.

`pdfx.xcodeproj` builds a sandboxed version in Xcode. Choose your own team and bundle identifier there. Change `project.yml`, not the project file, and regenerate it with [XcodeGen](https://github.com/yonaskolb/XcodeGen).

### Your own settings

The build merges `Local/Info.plist`, when there is one, over `scripts/Info.plist`. After `install` it runs `Local/after-install.sh` with the path of the installed app, when that script exists. Git ignores the `Local` folder, so personal settings stay out of commits. Set `PDFX_NO_LOCAL=1` to build without them.

### Links from your own server

pdfx can open `pdfx://` links that a page on your own server sends. This is off unless `Local/Info.plist` turns it on:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleURLTypes</key><array><dict>
<key>CFBundleURLName</key><string>PDF link</string>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>CFBundleURLSchemes</key><array><string>pdfx</string></array>
</dict></array>
<key>PDFXLinkServer</key><string>https://files.example.com</string>
<key>PDFXLinkServerName</key><string>the file server</string>
<key>PDFXLinkFolders</key><dict>
<key>work</key><string>Library/CloudStorage/Example/My Drive</string>
</dict>
</dict></plist>
```

`pdfx://open/work/Plans/plan.pdf` then opens `Plans/plan.pdf` in that folder of your home folder, so markups save to the original. If the file isn't there, pdfx downloads `https://files.example.com/work/Plans/plan.pdf?raw` and adds "(server copy)" to its name. Saving a copy doesn't change the original. Copies stay in `~/Library/Application Support/pdfx/Server Copies`.

A link can carry the server file's `size` in bytes and `modified` time in Unix seconds. pdfx then downloads the server's file when it is newer than the local one and a different size. With an `id`, which must be a UUID, pdfx sends `POST /opened/<id>` to the server once the PDF is open, so the page that sent the link can close. Any web page can open a `pdfx://` link, so pdfx refuses one that uses `..` to leave its folder or doesn't name a PDF. It does follow symlinks in the folder, because Google Drive uses them for shortcuts. Your server decides who may download.

### One page per wheel notch

A free-spinning mouse wheel sends many events per notch, which turns several pages at once. A mouse helper can tag each wheel event with the whole notches turned since the previous event. In Single Page and Two Pages view, pdfx then turns exactly one page per notch. A page taller than the window scrolls first and turns at its edge. Continuous view and untagged events scroll normally.

The tag is a 64-bit number in the event's `eventSourceUserData` field: `0x4D415750` in the upper half and a signed notch count in the lower half, positive toward the start of the document. No public helper sends it yet.

## Tests

```sh
scripts/build.sh unit       # unit tests, no window
scripts/build.sh test       # app tests; opens a window
scripts/verify_v1.sh        # both, plus a source check and a build
PDF_TEST_FILE="/path/to/a.pdf" scripts/verify_v1.sh
```

Use a readable, unencrypted sample for the last command. It adds a cold open through Launch Services and 20 document switches. The full check also inspects saved files with qpdf and Poppler when Homebrew has installed them. App tests run in your login session, open a window and a file picker, and write only temporary test PDFs. If macOS can't capture the test window, the test checks layout and draws the visible page offscreen, so `.build/native/reader.png` can be an offscreen rendering.

### Measuring page turns

In Single Page at Fit Page, pdfx prepares the neighbouring sheets on a background reader. A turn can show the prepared image while PDFKit fills in its tiles. The image goes away when the tiles are ready, on a click, or after 250 ms. Each viewer keeps at most three images of about two megapixels each. PDFKit and Core Animation use additional memory. Encrypted PDFs, unsaved changes, other zoom modes and cache misses use normal PDFKit drawing.

Run `scripts/benchmark-flips.sh` for three alternating pairs of fresh processes per fixture, all using the same optimized binary. Keep the window size, sidebar, display scale and machine load consistent. For individual runs, use the commands below. Replace `1` with `light` for the lighter fixture.

```sh
PDFX_FLIP_BENCHMARK=1 PDFX_DISABLE_PREFETCH=1 scripts/build.sh test
PDFX_FLIP_BENCHMARK=1 scripts/build.sh test
```

Each run turns ten pages forward and ten back at about 300 ms intervals. Each synthetic sheet contains 12,000 ellipses (120 for `light`), a distinct position marker and an alternating background colour. The test checks the requested page, marker and colours, then exercises rapid reversal, zoom and edit invalidation.

- **Dispatch** ends when the next or previous page command returns.
- **Whole page** measures time to continuous full coverage by a prepared image or completed tiles. **Native tiles** counts only PDFKit’s own tiles. Both are sampled from the app’s layer tree with a requested 1 ms pause between samples. The test fails if it cannot identify populated tiles at the end of a turn.
- **Uncovered partial** counts turns where some tiles had pixels and others were empty without a full preview covering them. This measures the opportunity for flicker. The compositor can skip intermediate states. The test works with the display asleep and cannot measure physical screen presentation.
- Each summary reports the median and nearest-rank 95th percentile. RSS is in MiB and can miss peaks.

#### Baseline on 2026-12-19

M4 Pro, macOS 27.0.1, 1,200 × 850 window, 2× backing scale, sidebar visible. Each row pools 60 turns from three fresh processes. The session was locked, so the figures describe layer readiness. RSS is the median of the three end-of-run samples.

| Fixture | Prefetch | Whole page median | Whole page p95 | Uncovered partial | Native tiles median | RSS |
|---|---|---:|---:|---:|---:|---:|
| Dense | Off | 67.3 ms | 85.2 ms | 50/60 | 67.3 ms | 392 MiB |
| Dense | On | 7.6 ms | 11.6 ms | 0/60 | 50.7 ms | 435 MiB |
| Light | Off | 46.0 ms | 48.8 ms | 59/60 | 46.0 ms | 137 MiB |
| Light | On | 11.1 ms | 17.0 ms | 0/60 | 54.2 ms | 177 MiB |

### Measuring viewer performance

```sh
PDFX_BENCHMARK="/local/path/to/catalogue.pdf" scripts/build.sh test
```

Use the same multipage, unencrypted PDF with commenting enabled for both builds. The benchmark makes a temporary copy, times page jumps and zoom, edits a text box nine times, saves and reopens a copy, then drags a callout on a synthetic page. Use a fresh process for each run and alternate builds. Compare median times (the upper middle sample for even counts) and check the number of reused neighbouring previews.

Jump dispatch ends when PDFKit has selected the requested page. Jump plus draw also renders the page into a 1,100 × 780 bitmap. Neither measures when the display presents the final frame. Preview timing ends when all visible thumbnail images are cached. RSS is sampled at two points and can miss peaks.

### Measuring tool latency

```sh
PDFX_TOOL_BENCHMARK=1 scripts/build.sh test
```

The tool benchmark opens a synthetic sheet and sends native keyboard and mouse events to the test window. It checks the active tool, ink path length, callout position, visible annotations and undo state. For a comparison, use the same test sources and optimized build settings in both revisions. Alternate fresh processes and compare the medians across runs.

- Shortcut timing covers event handling. The layout measurement also requests layout, display and a Core Animation flush.
- Pen tail timing samples the end of a 4,160-move stroke. Completed opaque segments stay on separate layers during drawing. The saved stroke is one ink path. Translucent previews keep a single path to avoid darker joints.
- Callouts run on a plain page and a page with 1,000 other annotations. The full gesture includes mouse-down, 120 moves with layer flushes, mouse-up and undo. Events run back to back without simulated human pauses.
- Inspector timing measures the controller update. Inline typing inserts text through NSTextView. Flushing submits layer changes and does not wait for display refresh. RSS samples can miss peaks.

## Reporting problems

Open an issue with the app version, the macOS version and the steps that show the problem. Issues are public, so attach a made-up PDF instead of a private one. Test files in this repository are made up too.

## License

pdfx is released under the [MIT License](LICENSE). The IBM Plex fonts in `Store/Resources` are copyright IBM Corp. under the [SIL Open Font License 1.1](Store/Resources/IBM-Plex-OFL.txt).

pdfx is an independent project. Bluebeam, Acrobat, Chrome and other product names belong to their owners.

# Kamiro fix log

## 2026-12-31 Several AVIF conversions at once never ended

Symptom: the unit tests hung on GitHub's three-processor Mac until the job was cancelled after six hours. On a ten-processor Mac, twenty AVIF conversions at once hung the same way, and the app starts every selected file at once (1.7.1 too).
Cause: `Converter` wrote pictures on Swift's own threads, of which there are only as many as processors. ImageIO's AVIF encoder waits for threads of its own; with every Swift thread waiting in it, it got none. A Spotlight query was stuck behind them too.
Fix: `Converter.onPictureQueue` writes pictures on a queue of their own, at most half as many at once as there are processors: nearly as fast as all at once, and up to four times faster than one by one. One stopped before its turn isn't written. `tools/ci-test.sh` stops stuck tests after five minutes and prints where they are.
Rule: A system call that waits for other threads (encoders, synchronous queries) doesn't run on Swift's threads when several can run at once: give it a queue. Test it with more at once than there are processors.

## 2026-12-30 Converted photos lost their date, camera and place

Symptom: a photo converted to HEIC, PNG or another format had no date taken, camera or location; WebP lost the color profile too. Smaller for Email could also make a file bigger than the original.
Cause: `Converter` drew the picture and wrote only its pixels. The tests looked at the size and format of the result, never at what the file says. cwebp drops the details and the profile unless it gets `-metadata all`. Nothing compared the two sizes.
Fix: `Converter.details` copies the source's metadata, without what describes its own pixels (orientation, dimensions, compression). Smaller for Email leaves out the place, since those files are sent to others, and makes nothing when the result isn't smaller. JPEG 2000 still has no details: macOS doesn't write them.
Rule: A test of a conversion checks what must survive it (details, profile, orientation), not only that a file came out.

## 2026-12-25 The top of the sidebar and of the page slid under the toolbar

Symptom: without Full Disk Access, the window opened with the sidebar and the Home page cut off at the top, under the toolbar, and empty space below. The banner that caused it was out of sight too.
Cause: the banner's text had `fixedSize(horizontal: false, vertical: true)`. NavigationSplitView asks its columns for their smallest size at almost no width; the text answered with one line per word, about 1,500 points, and the columns were laid out that tall, centered in a 770-point window. Test runs count as having access, so no snapshot showed the banner.
Fix: `FullDiskAccessBanner` has no `fixedSize`; its text still wraps. The self-test compares the columns' height with the window's, and the `access-banner` snapshot shows the banner.
Rule: Don't put `fixedSize(vertical: true)` on wrapping text in a window's columns, outside a scroll view: it becomes the window's smallest height. Give every state that test runs switch off (a missing permission, a banner) its own snapshot.

## 2026-12-24 The empty rows below a short folder kept old stripes

Symptom: going from a long folder to a short one with the keyboard in the address bar left the empty rows without stripes; after a switch from light to dark they were white.
Cause: AppKit draws those stripes in a subview of the table that only redraws when asked, not when it's resized. Clicking in the list asks, so it went unseen. The fix of 2026-11-20 marked the table, not that view.
Fix: `FileTable.didAddSubview` makes every view but the rows redraw when it's resized.
Rule: When a view shows old content, find which view or layer draws it before marking its parents for redrawing.

## 2026-12-24 Half of the Settings snapshots showed the main window

Symptom: every other `settings-<tab>` picture was the browser window.
Cause: `WindowShot.otherWindow` leaves out the front window by default. After the first picture that's Settings itself.
Fix: `Snapshot.swift` names the browser window as the one to leave out.
Rule: In a loop that brings windows to the front, say which window to leave out; don't rely on which is in front.

## 2026-12-24 Releasing always ended with "the feed doesn't show … yet"

Symptom: `tools/release.sh` tried for 5 minutes, then warned that the feed didn't show the new version, though it did.
Cause: `curl … | grep -q` under `pipefail`: grep stops reading at the match, curl fails writing to the closed pipe, and the whole line counts as failed.
Fix: grep reads to the end, with its output sent to /dev/null.
Rule: Under `pipefail`, don't end a pipe with a command that stops reading early (`grep -q`, `head`) when its result is tested.

## 2026-12-24 Searching a disk Spotlight doesn't index showed nothing

Symptom: on a USB disk with indexing turned off, a search showed "Loading…" for minutes; in /tmp it found nothing, though the file was there.
Cause: the search only asked Spotlight. Without an index Spotlight finds nothing, or reads the whole disk before it answers a synchronous query.
Fix: `Search.isIndexed` asks Spotlight for a few of the folder's own items, for 1 s at most. When it doesn't know them, `Search.walk` reads the folder itself: results show as they're found, and leaving stops it.
Rule: Don't assume Spotlight has an index. Give every query a time limit or another way, and show the results of slow work as they come.

## 2026-12-24 A big folder didn't show new files while others kept arriving

Symptom: during a download of many files, the list stayed as it was until they stopped.
Cause: each change started the reading over (`refresh` cancels the load in progress), so a folder that takes longer to read than the time between two changes was never read to the end.
Fix: `BrowserModel.folderChanged` lets the reading finish and reads again after a pause as long as the reading took.
Rule: An event that repeats must not restart the work it asks for. Finish, then do it once more if something changed meanwhile.

## 2026-12-24 The build installed an app with a broken signature

Symptom: `./build.sh` said "installed … (signed: …)", but the app's signature didn't verify. After a branch switch it also stopped with "binary is older than …" though nothing was wrong.
Cause: the script took the first certificate listed, which can be listed and still not sign, and hid codesign's failure with `|| true`. A branch switch gives sources new dates without anything to link, so the binary's date stays old.
Fix: `build.sh` tries each certificate on a small file and uses the first that signs, stops when signing or verifying fails, and replaces the installed app only after that. It also stops when compiling fails; a binary that is only older than its sources is linked again.
Rule: Never hide a signing failure. Verify the finished app before it replaces the one that works.

## 2026-12-24 Quitting during a copy left half a file
Symptom: closing the last window or pressing ⌘Q while files were being copied quit at once, in the middle of a file.
Cause: applicationShouldTerminateAfterLastWindowClosed is true and nothing answered applicationShouldTerminate, so the process ended under copyfile. A name conflict asked in a window that had closed also waited forever.
Fix: AppDelegate asks (Quit When Finished, Stop and Quit, Cancel) and TransferCenter.quit waits for every transfer to clean up; a conflict moves to another open window, and with none left both items are kept.
A first version answered .terminateLater; a small test program hung on it when terminate came from a main-actor task, because the main queue the transfers need was busy. Both choices now answer .terminateCancel and quit again once idle.
Rule: an app that writes files in the background answers applicationShouldTerminate, and doesn't use .terminateLater to wait for main-actor work. A question tied to a window needs an answer for when that window closes.

## 2026-12-24 Move to Trash and Replace did nothing on a disk without a Trash
Symptom: on a server's share, ⌘⌫ only beeped and Replace failed. Found by reading the code; the tests act out a disk without a Trash, no real share was used.
Cause: FileManager.trashItem throws featureUnsupported there, and it was treated like any other error.
Fix: TrashCan.put throws NoTrash; Move to Trash then offers Delete Immediately, and Replace sets the old item aside under a hidden name, deletes it once the new one is in place, and says so in the sheet.
Rule: every use of the Trash has a path for a disk that has none, and it tells people the item will be gone for good.

## 2026-12-24 Sorting by size fell back to names after a refresh
Symptom: with folder sizes known, any change in the folder put its subfolders back in name order.
Cause: BrowserModel.load sorted the new listing without the measured sizes, and no new size came to sort it again.
Fix: the read gets the sizes known so far, and sorts again if some arrived meanwhile.
Rule: every path that sorts a list passes the same inputs; a reload is one of them.

## 2026-12-24 Undo stopped at the first item that couldn't go back
Symptom: undoing a move of several items put some back, beeped, and left neither Undo nor Redo for them.
Cause: FileChange.undo threw at the first error, so what it had already done was never recorded.
Fix: undo goes on past an item that can't go back, reports it, and returns what it did for the Redo.
Rule: a batch on disk returns what it did along with what failed, never only the error.

## 2026-12-24 A Replace that failed or was stopped left nothing in place
Symptom: the old file was in the Trash and the new one never arrived. Moving “b/b” over “b” sent both to the Trash.
Cause: TransferEngine trashed the old item before the copy and never put it back; nothing checked that the new item was inside the old one.
Fix: the old item goes back when the new one doesn't make it (SetAside), and an item can't replace itself or a folder it's in.
Rule: whatever is moved out of the way comes back on every way out that isn't a success.

## 2026-12-24 Renaming a file to “sub/name” moved it into another folder
Symptom: a “/” typed in a name moved the file into that subfolder, with no warning.
Cause: NameCheck refused “:” but not “/”, and URL.appending(path:) reads it as a path.
Fix: NameProblem.slash, with its own message.
Rule: text people type as a name is checked for “/” before it's appended to a URL.

## 2026-12-11 Relative directory symlinks wouldn’t open
Symptom: Opening a valid relative directory symlink (`WoW -> wow-data`) showed “This folder isn’t there anymore.” instead of listing the target folder, and opening a broken symlink or symlink loop failed silently.
Cause: `FileManager.default.contentsOfDirectory(at:)` does not follow a trailing symbolic link on macOS and fails with `ENOTDIR` (mapped to `FolderError.notFolder`). In addition, `IconCache` keyed file symlinks by extension alone, and `FolderSizes` / `PropertiesView` queued directory symlinks for folder-size measurement.
Fix: Added `FileKit.Symlink.resolve(_:)` (resolving each relative target against the link’s own parent directory, detecting broken links and cycles), updated `FolderReader.list` and `DiskUsage.scan` to resolve a trailing root symlink while keeping logical child URLs, excluded symlinks from folder-size measurement and `IconCache` extension sharing, added broken/loop error states and alerts, and showed the symlink target in Inspector and Properties.
Rule: Resolve trailing symbolic links (relative to each link’s parent directory, with cycle detection) before calling `FileManager.contentsOfDirectory(at:)`, and never follow symlinks during recursive size walks.

## 2026-11-19 The list lost the keyboard after a folder that couldn't open
After the window showed "Kamiro can't open this folder" and went back to a readable folder,
the list was built again and asked for the keyboard before it was in the window, so the ask
was dropped: arrows, Return and ⌘X did nothing until a click. Found by the M2 self-test.
Fix: DetailsCoordinator keeps the focus request until the table has a window, and
FileTable.viewDidMoveToWindow runs it.
Rule: an NSView inside SwiftUI can be created before it has a window; any request that needs
the window (first responder, scroll, sheet) waits for viewDidMoveToWindow.

## 2026-11-19 Reading a big folder waited behind the redraw
Clearing the list redrew the window before the read started, adding about 50 ms on 10,000
files (the 300 ms check failed at 303 to 310 ms).
Fix: BrowserModel starts the read in a detached task before it touches the observed state.
Rule: start slow background work first, then change what SwiftUI watches.

## 2026-11-19 Switching from icons to columns crashed
Going from the icon view to the column view with a folder to open crashed, either inside
Observation (SwiftUI tracking) or with NSBrowser's "not a valid set of index paths". Found by
the full M3 snapshot run; present since S-020.
Fix: ColumnBrowser.updateNSView hands the sync to the next main-queue turn instead of building
columns inside SwiftUI's update, and ColumnCoordinator.show opens the folder's column before
selecting rows in it. The FSEvents watchers now retain their callback box too.
Rule: an AppKit view that builds SwiftUI views of its own (NSBrowser's preview column, hosted
cells) is driven after updateNSView returns, not from inside it; and NSBrowser selects only in
columns it has loaded.

## 2026-11-20 Folder sizes kept the CPU busy for hours
In a folder holding ~/Library, Kamiro measured sizes without end: Library changes all the time,
each change put it back in the queue, and each walk took minutes (34 min of CPU in 1 h 40).
Found while running the self-test beside the installed app.
Fix: FolderSizes waits FolderSize.recheckDelay (ten times the last measure, at least 2 s) before
measuring a folder again, and measures at utility priority.
Rule: work started by file-system events is spaced by what it costs, never repeated on every event.

## 2026-11-20 Test runs changed the real window size
APP_SNAPSHOT_MIN=1 shrank the window, and macOS saved that frame in the real defaults, so the
next self-test ran in a narrow window and failed.
Fix: tools/snap.sh and tools/selftest.sh put "NSWindow Frame browser-AppWindow-1" back on exit.
Rule: a test run restores every real setting it can touch, including ones macOS writes for it.

## 2026-11-20 Light stripes in a dark list
Switching to dark mode while the toolbar search field had the keyboard left the details list's
empty rows (below the last item) in their light-mode colors. The table repainted its rows but not
the stripes drawn past them. FileTable now marks itself and its clip view for redrawing in
viewDidChangeEffectiveAppearance. Seen in the search-results-dark snapshot.
Rule: an AppKit view that draws its own background redraws it when the appearance changes; check the dark snapshot of every page that leaves the keyboard outside the list.

## 2026-11-20 External drives showed "Zero KB" free
The status bar and the new Home page read volumeAvailableCapacityForImportantUsage, which is 0
on some external and network volumes, so a 4 TB drive with 1.3 TB free showed "Zero KB".
Found by the Home page snapshot.
Fix: Volumes.availableSpace falls back to volumeAvailableCapacity when the important-usage
value is 0.
Rule: "important usage" space is for the boot volume; for any other volume, check it against
the plain free space.

## 2026-11-20 snap.sh didn't put the real window size back
restoreFrame wrote the saved frame with `defaults write` without a type, and the frame string
(with its JSON tiling state) didn't parse, so a snapshot run left the real window at the test
size. Fix: `defaults write … -string`.
Rule: write saved strings back with an explicit `-string`; `defaults` reads untyped values as plists.

## 2026-11-20 Column view: columns seemed not to resize, and an empty column followed the preview
NSBrowser's user resizing only works from a small "||" grip at the bottom of each column, which
people don't find (and which is off screen when the window is taller than the display). The
preview column was sized like a folder column: a file has no children, so it got the 160 pt
minimum, and the rest of the browser stayed empty, which read as a third, dead column.
Fix: FileBrowser takes clicks on the whole edge between columns (hitTest, mouseDown, cursor
rects) and the coordinator keeps the chosen widths per folder; the preview column widens to
the right edge after every layout (tile). Found by the owner.
Rule: an AppKit control's built-in affordance isn't enough if people can't find it; check
the whole hit area, and size special columns (previews, footers) on their own, not by the
rule for ordinary ones.

## 2026-11-20 Scrolling 10,000 icons and reading a big folder were over budget
The self-test's scroll check took 17.7 to 18.2 ms a step (limit 16) and the 10,000-file read
300 to 304 ms (limit 300). Shipped that way in 1.0.0.
Profiled with `sample` during the self-test:
- Asking QLThumbnailGenerator for a thumbnail waits on its queue (dispatch_sync): 13% of the
  scroll time on the main thread. Thumbnails.load now asks from a queue of its own.
- IconCell.layout measured the name (cellSizeForBounds) and set every frame on each pass,
  even for an unchanged reused cell: 24%. It now skips when size, icon size, name and
  rename state are the same as last time.
- FileItem.init made each URL canonical, and standardizing checks the disk (a stat per file):
  half of FolderReader.list. The listing now makes the folder canonical once and builds its
  children's URLs from it.
Rule: profile before guessing; on main, never call an API that waits on another queue, and
in per-item code (cells, listings) never touch the disk for what the parent already knows.

## 2026-11-20 Compress kept the file's extension in the zip's name
Compressing “Capture d’écran 2026-11-17 at 18.25.11.png” made “… 18.25.11.png.zip”. That was
the Finder's way, copied on purpose in S-035, but the owner wants the extension gone.
Fix: Archive.name drops a single file's extension (“report.zip”); a folder keeps its whole
name even with dots in it (“My.Project.zip”).
Rule: a name built from another file's name splits off the extension only for files, never
for folders, and the owner's habit wins over copying the Finder.

## 2026-11-20 A server asked for its shares again right after a disconnect
Ejecting HomeServer's last share, then clicking HomeServer, showed “didn't list its shares”
and macOS's share picker: `smbutil view -N` reused the session being closed and got
“server rejected the authentication”. A moment later the same command worked.
Fix: ShareList tries the open session, then a new one (-f), then guest (-g) before giving up.
Rule: anything that asks a server right after a disconnect retries on a fresh session before
reporting the server as closed.

## 2026-12-10 The self-test failed three layout checks on every run, and CI did not compile
Three checks failed on every run, before the kit update too: "the preview column reaches the
right edge" (gap -266), "dragging the edge between two columns…" (gap -346) and "the inspector
takes room from the list…" (columns 408 in 360). The app's layout was right; the checks measured
the wrong window.
- The inspector check: the window opens from the saved frame "NSWindow Frame browser-AppWindow-1"
  in the app's real defaults, which tools/selftest.sh did not clear (-ApplePersistenceIgnoreState
  does not cover it). The owner's window was 821 wide, not the default 1080, so the list had 621
  points and the columns (408) did not fit next to the inspector. selftest.sh now deletes that
  key before each run (it already restored it afterwards).
- The columns checks: even at 1080 the sample tree needs 360 + 160 + 160 points of folder columns
  plus the preview's 200 minimum, 6 points more than the browser had. By design the preview then
  keeps its minimum and the columns scroll. The check now widens the window to the room the
  scenario needs (columns, preview minimum, the 80-point drag).
- CI (macOS 26 SDK, Swift 6.3) could not compile NSMenuItem.preferredImageVisibility, a macOS 27
  SDK API; #available is a run-time check and does not hide a symbol from the compiler. The
  three uses are now inside #if compiler(>=6.4), the Swift that ships with the macOS 27 SDK.
- The cloud-icon check waited 2 s for SwiftUI's redraw and failed once in three full runs; it now
  waits up to 6 s.
Rule: a self-test sets up the conditions it measures (window size, room) instead of trusting
the machine's saved state; and code that names a newer SDK's API needs #if compiler(>=...),
not only #available.

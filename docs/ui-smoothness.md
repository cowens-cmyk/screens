# Keeping the window smooth

The booth Mac has room to spare; when Screens stutters it is the main thread
doing work every frame that it doesn't need to. Finder stays smooth because it
does none of it. These are the rules the app keeps, and where each lives.

## The plan page

The whole-plan page (`ServiceContinuousView.swift`) is one non-lazy column of
every item, so anything each item does per frame is multiplied by the plan.

- **One measurement per scroll frame.** Items and grids note their place in
  the page's content (`PresentCardFrames.noteDoc`, `noteDocGrid`) with
  `onGeometryChange`, which a scroll doesn't change. The page measures where
  its content sits in the scroll view (`contentOrigin`) once per frame, and
  every place on screen follows from that (`PresentCardFrames.frame(_:)`).
  No GeometryReader per item: its content re-ran for every item on every
  frame of a scroll or a glide.
- **Rows near the screen.** A grid works out which rows are near the screen
  as the page moves (`GridPlace`), and acts only when that changes. Rows come
  in without animation, even during a glide.
- **Sticky headers.** `StickyHeader` keeps its offset in its own state, set
  only when it changes: only the header that is stuck redraws while the page
  scrolls. Its frosted backdrop is there only while it is stuck.
- **The selection.** The page sits behind an equatable wrapper and reads the
  selected item from `PlanPageFocus`. A plan-list click, a fire or anything
  else that re-runs PlanShell doesn't rebuild the page, its grids or tiles;
  `PlanPageFocusFollow` scrolls, and grids ask `pastesAtEndCheck` when a
  paste comes.
- **Nothing a pick writes is read where the cards are built.** Measured
  with `scripts/perf/present.sh` and Instruments (SwiftUI and Time Profiler
  templates against the staged perf build), each of these re-ran every card,
  grid and tile on a pick, an 80 ms freeze per click:
  - The `ScrollPosition` binding sat in the GeometryReader that holds the
    whole page; a pick writes it. `PlanPageScrollPosition` reads it.
  - One `headerHeights` dictionary was read by every card. Each card's
    `StickySection` measures its own header; `HeaderHeightBox` mirrors them
    for the scroll actions, unobserved.
  - A grid's tile frames are in `TileFrameBox`, not `@State`, reported with
    `onGeometryChange`.
- **No `@AppStorage` in any view.** It re-runs every view holding one on any
  write to UserDefaults, whatever the key, and the app writes defaults all
  the time (the stage mode when the next item goes live, timers, the
  scheduler, AppKit's window state). The window's root held nine and every
  slide thumbnail one, so each write re-ran the window and every thumbnail.
  `@HotDefault` (HotDefault.swift) is the same declaration over one observed
  cell per key, which notifies only when that key's value changes; the page
  reads its four grid settings from `HotDefaults`. Menu `Commands` keep
  `@AppStorage`. A source sweep fails on an `@AppStorage` in a view.
- **The window's root doesn't hold the selection.** `PlanShell` owned the
  selected item and the page's scroll mark as `@State`, so every pick re-ran
  it and with it the top bar, both panels and every button and menu (36
  buttons and 13 menus a click in Instruments). The selection is a
  `PlanPageFocus` it owns and only sets; `PlanHandle`, the plan list's
  follower and the page read it. The scroll mark is in
  `PresentFocusScrollBox`, observed only for a reselect. `PlanShell` ticks
  the body meter: a pick or a fire shouldn't show it in `perf.mark`.
- **A glide builds where it lands, a row a frame.** After a pick the page
  glides for 0.3 s, and what stuttered was the glide, not one freeze: Time
  Profiler showed 2.6 frames per click over 9 ms and 1.5 over 17 ms (worst
  44-49 ms), each a frame where three or four rows of tiles were made at once
  as they came near the screen, for every item the glide passed as well as
  the one it was going to. A row of five tiles takes 10-14 ms to make.
  - `PageGlide` holds where the page will land. While it is set, `GridPlace`
    gives each grid its rows for the landing, not for where it is, so the
    items passed stay empty cells and the landing's rows are made on the way.
    `PageGlideEnds` puts each grid back to its real place when it lands.
  - `RowBuildPacer` makes one row, in one grid, per frame for the whole
    page: the grid whose missing row is nearest the screen first, and rows
    are let go only when none is waiting to be made. A row costs about
    30 ms to make, nearly all of it SwiftUI building the tiles' views (the
    app's own code in that frame is about 1 ms), so when matters more than
    how: rows on screen, or where a glide lands, are made at once a row a
    frame; the rows around the screen wait until half a second after a
    pick, a click or a fire, then come 50 ms apart, where a 30 ms frame
    moves nothing. The operator's own scrolling doesn't hold them back:
    the rows ahead of a scroll keep being made so it never reaches empty
    cells. `perf.rows` (test builds) logs when rows were made and let go
    after each glide.
  - Each row is a `GridRowSwitch` reading its own `GridRowFlag`. The built
    rows used to be a set in the grid's state: adding a row re-ran the grid
    and every tile already built in it (a tile takes a closure, so it never
    compares equal).
  - A row not built yet is a faint slide-shaped box.
  - Tile frames (for drops and the selection box) come from the grid's
    cell size; a tile measuring itself was revisited, per tile, on every
    frame of a scroll.
- **A pick's anchor is the top of its item's section** (`StickySection`),
  not the item's header: stuck, the header sits at the bottom of its
  section, and a jump up to an earlier item landed there, a grid's height
  short of its top. `scripts/perf/landing.sh <label>` clicks down, up, down,
  up and fails unless each lands with its item's top at the top.
- **Tiles.** Anything a tile works out from its slide that takes more than a
  lookup is cached by slide (`TileStepCache` for animation steps), not done in
  `body`.
- **A tile's picture is keyed by its slide**, not by its deck. The key was
  the deck's stamp, so moving, dropping or retyping one slide drew every
  slide of the deck again, and each tile updated a second time as its
  picture landed: on Nov 22 the 109-slide sermon's drags and drops during
  the service ran 100-1200 ms passes for seconds after each, with
  thumbnail bodies at up to 192 a second. `ThumbnailStore.slideFingerprint`
  is the slide's own content (worked out once per slide per deck change)
  with the deck's size; a library or theme view's own stamp still decides.
  `scripts/perf/edit-storm.sh` (40 drops, a deck growing from 8 to 48):
  thumbnail bodies 2590 to 1726, main thread 4.0 to 3.4 s, worst frame 86
  to 65-78 ms. The saving grows with the deck.

- **Accessibility.** Each slide tile is one accessibility element (a button
  with its number and label), not one per text run and overlay. Something on
  the booth Mac reads the window's accessibility tree, and SwiftUI answers
  for every view it can see: on Nov 13 that was a quarter of the sampled
  freezes and one 130 s stretch at full load.

## The plan list

`RunOrderList` (ServicePlannerView.swift) builds every row, its menus and
lighting positions in one body, so that body should run for plan edits, not
clicks. Measured with `scripts/perf/present.sh`: a plan click ran it twice
(44 rows) before, none now (the List itself still redraws its 22 rows when
its selection moves).

- **Equatable.** PlanShell re-runs on every click and hands the list new
  closures; `.equatable()` compares the model, controls, render context and
  plan only. The closures read PlanShell's live state when called.
- **No `@Binding` for the current item.** A stored `@Binding` re-runs its view
  whenever the value changes, read or not (SwiftUI's `_printChanges` showed
  `_selectedItemID changed` per click). The list holds `RunOrderCurrentItem`,
  a plain value; `RunOrderCurrentFollow` binds to it.
- **Marks.** Selection, current item, drop target and row frames are in
  `RunOrderMarks`. The body reads only `multi` (the selection while more than
  one is in it). Row backgrounds, the live badge (`RunOrderLive`), the drop
  ring and the highlight read what they show.
- **Row frames** go to a `RowFrameStore`, observed only for the followed row;
  the marquee asks for them at each press.
- **Menus are built when they open** (`RunOrderMenu`), not with every row:
  the List redraws its rows on each click.
- **One container per row**, header or item: a bare `if` at the top of a
  lazy row makes SwiftUI run every row to learn its shape.

The media bin keeps its hovered and previewing tile in `MediaBinHover`, read
by the tiles: as `@State` on the bin each pointer move re-sorted the library.
Its selection is in `MediaBinSelector` for the same reason. A tile reads what
a drag of it carries in its body, because SwiftUI keeps the first drag's
payload until the body runs again.

**Edit's sidebar opens and folds in one step.** `toggleSidebar`'s slide puts
every table in the window in AppKit's live resize. A `List` removed meanwhile
(the plan panel's, on the way to Edit) builds its rows once more as it leaves,
on a view graph that's gone, and SwiftUI ends the app. `PlanShell` sets
`isCollapsed` on the split view item instead. The window answers
`toggleSidebar` itself, so the controller is found from the split view.

`RunOrderList` and `MediaLibraryView` tick the body meter (`perf.mark`,
`perf.bodyStorm`).

## What a tile costs

Measured 2026-11-16 with Time Profiler on the perf plan (five across, M1
Max), one build with the tile's pieces switchable, 12 picks each:

| Tiles | Frames over 14 ms after the first pass | Their total |
|---|---|---|
| As shipped | 25 | 612 ms |
| No drop target, right-click menu or drag source | 15 | 323 ms |
| Picture and caption only | 14 | 316 ms |
| Empty cells | 1 | 15 ms |

- A tile takes about 5 ms to make, almost none of it the app's code: it is
  SwiftUI building the tile's views (`_makeView` for the context menu, the
  drop target, the drag source, gestures, accessibility), graph
  bookkeeping, and generic metadata. Half is the three per-tile
  interactions, half the picture and caption.
- Every built tile is also revisited on each frame of a scroll (anything on
  it that needs its place on screen: the drop target, an AppKit-backed
  view), and adds to each update of the window.
- Tried and not kept: making rows in one change instead of one a frame (same
  total, one 60 ms frame instead of two of 30; a fire landing on it would
  wait twice as long); laying a row's tiles over its empty cells as an
  overlay so the page's layout doesn't change (no difference: the cost is
  the tiles, not the layout); narrower bands of built rows (5-8% less work,
  empty cells sooner when scrolling).
- Done since (see the next section): one drop target and one menu per grid.
  The drag source stays on the tile. What is left of a tile's cost is its
  picture and caption.

Timing on this Mac drifts by half again for minutes after a build (the same
build read 40 and 20 ms for a first pass in back-to-back rounds), so compare
builds interleaved in one batch, twice, and wait for the load to settle
first (`run.sh` has `await_quiet`).

## One drop target and one menu per grid

A slide grid has one drop target (`SlideGridDropDelegate`) and one
right-click menu (`GridMenuContent`) for all its tiles, and works out the
tile under the pointer from the tiles' frames (`SlideDropPlacement.tile`),
as it already did for drops in the gaps. `scripts/perf/grid.sh <label>`
checks both through the app's own drop and menu code.

- **Why.** SwiftUI lays a real AppKit view (`_PlatformDraggingDestinationView`)
  over every `.onDrop`, and builds a context menu's machinery for every view
  that has one, so each tile paid for both when its row was built, and each
  drop view was one more thing to place on every frame of a scroll.
- **What it bought**, against 0.38.4, interleaved, three rounds of twelve
  picks: main-thread work in the 0.6 s after a plan click 247 to 215 ms
  (13% less), frames over 9 ms in the glide 1.9 to 1.2 a click, the first
  pass and the frames over 17 ms unchanged (25 ms; 0.9 a click, the rows
  built once the page is still). A wheel scroll down the page and back:
  3.9 to 3.35 s of work in 9.5 s (14% less), frames over 17 ms 56 to 45.
  Less than the switch-off experiment above suggested: turning the
  pieces off also skipped work the grid still does once.
- **The drop mark** (a line before or after a tile, a ring on it) is one
  layer over the grid reading `GridDropMarks`. As `@State` on the grid, a
  drag across the tiles re-ran the grid for each tile it passed.
- **The menu** is on the tiles' container. SwiftUI doesn't say where in a
  view a right-click was, so `SlideGridClicks` watches the app's clicks: a
  right-click or Control-click over a tile names that tile to its grid
  (`SlideGridMenuPress`) before SwiftUI sees the event, and the menu is
  built for it. Three rules keep it on the right slide:
  - SwiftUI learns of an observed change a moment later, not as it is made.
    Asked for the menu straight after the tile was named, it gave the menu
    built the time before, for another slide: 133 times in 200 in a probe,
    and never once `CATransaction.flush()` came first. Keep the flush.
  - The menu has items only for half a second after the click that named
    its tile; any other click forgets the tile. A menu asked for some other
    way (VoiceOver's, say) is empty and doesn't open. No menu is better than
    one for the wrong slide.
  - Every right-click counts as a change, so the menu is built again each
    time and shows what the last choice changed.
- **The drag source stays on the tile**, for two reasons found in a probe:
  - It is what makes a click on a slide fire while another app is in front.
    With a SwiftUI drag source under the pointer the window takes the first
    click (`acceptsFirstMouse` is true); without one that click only brings
    the window forward. An AppKit drag started from an event monitor fails
    the same way, and leaves SwiftUI's click handling waiting for a mouse-up
    it never gets.
  - A drag source on a container draws its picture in the middle of the
    container: SwiftUI centres a custom preview in the source view's frame,
    not on the pointer, and without one drags a picture of the whole grid.
  And there is nothing left to win there: a build with no drag source at
  all measured the same as one with it on the tile (216 and 215 ms a click).

## Measuring a click

`scripts/perf/present.sh <label>` (plan-list picks),
`scripts/perf/fire.sh <label>` (the arrow key, through item changes) and
`scripts/perf/landing.sh <label>` (where far jumps land) run the staged perf
build, and `scripts/perf/grid.sh <label>` checks a grid's drops and menus; `perf.mark` counts the bodies each one re-ran. For where
the time goes, record the same run with `xcrun xctrace record --template
'Time Profiler' --attach <pid>`: SwiftUI's own time shows up as layout and
graph updates, so the long freezes, not the totals, are what to compare.
For a real click's path (hit testing, the list's own mouse tracking,
gestures) where no pointer can reach the window, such as a locked screen:
write `click X Y [right|double] [cmd|shift]`, `key CODE` or
`scroll DY COUNT` (window points, origin top left; the scroll is wheel
events to the plan page) to `perf-input.txt` in the sandbox home, then
`notifyutil -p com.example.mxuslides.perf.input`; the app posts the event
into its own queue (`PerfHooks.postInput`, test builds only). `menu X Y`
asks SwiftUI for the right-click menu at a point (its items go to
`perf.menu`), and `dragover X Y PAYLOAD`, `drop X Y PAYLOAD` and `dragend`
hold, drop and take away a drag that isn't one: the calls AppKit makes for
a real drag, sent to the view SwiftUI lays over the drop target, so the
app's own drop code runs (PAYLOAD is a library id, a slide drag's text or
`file:PATH`). In place of X Y, `tile N ACROSS` is a point on tile N of the
topmost grid showing it. What these can't show is the drag source: picking
a slide up needs a real pointer.
`screencapture -l <window id>` still captures the window behind the lock.
What to compare is each click as a sequence, not its longest freeze: the
first pass, then every frame of the glide. From a Time Profiler export
(`xctrace export … time-profile`), take the main thread's busy runs (samples
not in `mach_msg`) in the 600 ms after each click: the first run is the
click's own pass; count the later runs over 9 ms and over 17 ms (a dropped
frame at 120 and 60 Hz) and note the worst. The SwiftUI template, recorded
from launch (`xctrace record --template SwiftUI --launch -- sandbox-exec …`,
so views have names), says which views those frames update.
To find what re-runs a view, `let _ = Self._printChanges()` in its body
(with stdout line-buffered) names the property; remove it before
committing. As of 0.38.3 a plan click's longest freeze is about 30-45 ms
(was 75-86), a fire within an item about 3 tiles, into the next item
about 1 grid (was every grid on the page). As of 0.38.4, against 0.38.3
interleaved on the same Mac: a pick's first pass 28 to 23 ms; frames over
9 ms per click 3.4 to 1.2 and over 17 ms 1.6 to 0.9, the ones left all
half a second after the click (the idle rows), none inside the glide.

## Periodic work

- A progress bar or countdown ticks in a `TimelineView` around only what
  changes (the bar, the time), at 10 Hz for bars and 1 Hz for times. Menus,
  gestures and lists stay outside it.
- A value set from a timer or a device poll is set only when it changes:
  Observation re-runs every view that reads a property on every set, equal or
  not (`DeckLinkOutputController.refreshStatus`, `AudioPlayer.refreshPosition`,
  `LiveAssist.heardLevel`).
- A fast value (a meter, a position) is read by the small view that shows it,
  never by a bar or a panel's top-level body.

## The window

- **Not movable by its title bar.** The main window runs its content up
  under a transparent title bar with the top bar drawn there. While it is
  movable, AppKit asks the content for its title-bar drag region after
  every layout, and SwiftUI answers by walking every clickable view in the
  window, the plan page's tiles included (`NSThemeFrame
  _regionForOpaqueDescendants` → `MultiViewResponder.addContentPath`): 13-14%
  of the main thread through a wheel scroll or a run of plan-list clicks.
  `TopBarWindowChrome` sets `isMovable = false` (back to true when it
  restores the window), and the bar's empty space moves it instead
  (`TopBarDragArea`, movable for that one drag). Against the same build
  with the window movable, `scripts/perf/volunteer.sh`, two rounds each
  (Nov 22, M1 Max): a scroll's frames over 33 ms 24 to 4-7, its worst frame
  86-101 to 48-55 ms; plan picks' busy runs over 9 ms 142-155 to 34-36.
- **Hover.** As tiles slide under a still pointer, SwiftUI sends a hover
  update each frame and brings the whole graph up to date first
  (`EventBindingManager.enqueueHoverUpdateIfNeeded`, 7-9%). It shrinks
  with everything else here; there is nothing of the app's own in it.
- **Rows kept and built ahead.** Tried and not kept (Nov 22): keeping built
  rows six screens out instead of two cut a scroll's frames over 17 ms by
  40% but doubled plan picks' frames over 33 ms (more built tiles for the
  glide to update); building two screens ahead made more frames over
  33 ms.

## Big plans

Nov 22's plan (a 115-slide message, songs of 30-43 slides, a 17-slide
pre-service loop, a 2560-wide window) was far heavier than the perf
library's 8-slide decks: on the booth, a plan click ran 100-260 ms passes
and a wheel scroll had frames up to 158 ms. `MXU_PERF_BIG=1` makes
`library.sh` build `library-<key>-big`, whose present plan has those
sizes (`make-library.py --big`), and makes `volunteer.sh` use it.

- **Rows at a fixed size** (`FixedRowFrame`). A row built or let go is the
  same size, and saying so keeps SwiftUI from measuring the row's tiles,
  and from them the whole page column, each time one comes or goes. Big
  plan, two rounds each: a plan click's frames over 33 ms 10-13 to 5-6;
  scrolling unchanged.
- **Tried and not kept:** no glide on a plan click (instant jump): 25%
  less work per click but the same worst frames (114-148 ms), which are a
  row of tiles made and measured; not worth the change in feel.
- **Accessibility.** The booth's SwiftUI accessibility tree is kept up to
  date only while some app reads Screens through accessibility; then it
  was ~20% of a scroll (`AccessibilityViewGraph.update`; the sandboxed
  copy, which nothing reads, 0 ms). On Nov 22 it was on from 6:33 AM
  through the service. Freshly relaunched with BetterSnapTool running it
  was off (0 ms), so BetterSnapTool alone isn't it. Any tool that reads the
  window's accessibility tree (UI automation, screen readers, remote
  helpers) turns it on until Screens quits; `perf.hitch.stack` lines that
  name `Accessib` show when.
- **First scroll after a launch** builds every row it passes for the first
  time: on the booth right after a relaunch, 93% busy and a 535 ms frame.

- **A lighter tile** (0.45.4). A tile that kept only its picture, number
  and title (a test, `MXU_EXP_LITETILE`) cut a big plan's scroll frames
  over 33 ms from 32-48 to 6-14 and a plan click's work by a quarter. Taking
  the tile apart one piece at a time (overlays, caption, the step-count task,
  accessibility) put the cost about evenly on the overlays, the caption and
  the task. Now, with every feature kept:
  - the group edge (`TileGroupEdge`, the bottom of the tile's shape), the
    outline, the lyric-follow suggestion and the LIVE tag are one overlay,
    not four;
  - the number and title are one text run (an en space at 11 pt is the old
    5 pt gap), in one frame instead of two;
  - the paged step count is worked out once per slide off the main thread
    (`TilePagedSteps`), not by a `.task` on every tile;
  - posters come from `ThumbnailStore.posterNow`, which loads each once and
    redraws only the views showing it, not a `.task` and state per poster;
  - the checkerboard under a picture is one path and one fill, not a fill
    per square (~700 a tile).
  Big plan against 0.45.3, two rounds each: a scroll's frames over 33 ms
  22-26 to 5, a plan click's work 2640-2760 to 2400-2420 ms and its runs over
  9 ms 73-76 to 52-55: about what the picture-only tile gave.
- **A poster that can't be made** (0.45.7). `posterNow` signalled its views
  when a load finished, found or not; with no file and no poster on disk
  the views asked again, another load started, and so on for good: the big
  perf plan, whose videos have no files, sat at 99% main-thread busy with
  nothing changing on screen (both builds, every phase). A miss now signals
  nothing and is retried only after 30 s, when a view asks. Idle went from
  99% busy to 0%.
- **Where a plan click's worst frame goes** (Nov 23, big plan, 0.45.7). A
  click's work comes in three parts (`volunteer-analyze.py --phase picks
  --timeline`): ~25 ms at the click, one 80-110 ms frame ~35 ms later as the
  glide starts, and 20-30 ms frames half a second after landing as the rows
  around the screen are made. In the big frame (`--worst 5`), making the
  landing's row is ~6%; most is SwiftUI bringing the page's views up to date
  as it measures the page (ScrollView sizeThatFits ~20%, alignment queries
  ~25% across it). Tried and not kept: alignment guides answered from a
  view's size (`FlatAlignment`) on items, rows and tiles, and each grid at a
  fixed size from its row count: the measuring shrank (alignment 349 to 264
  ms, page measure 96 to 67 ms) but a click's work and worst frames stayed
  within run-to-run noise (2426-2578 against 2433-2670 ms). Cutting the big
  frame further means the page holding fewer SwiftUI views (e.g. the grids
  in AppKit), not trimming these.
- **Islands, tried and not kept.** Each grid in a SwiftUI graph of its own
  (`NSHostingController` per item) made scrolling worse (frames over 33 ms
  30 to 40-45) and plan clicks no better: the work is the tiles, not the
  page around them.

## A fast scroll through a whole plan

Volunteers flick two fingers down Sunday's plan. On the booth (Nov 23, the
Nov 22 plan) the first pass down ran 10 frames over 33 ms in 4 s (worst
140 ms) while scrolling back over the same rows had none over 9 ms: the
cost is rows of tiles being made as they come near the screen, a 30 ms
frame each, and with them SwiftUI's hit-testing caches thrown away.
`scripts/perf/longscroll.sh <label>` (with `MXU_PERF_BIG=1`) measures it:
the page still for a while (`MXU_PERF_STILL`, seconds), six fires, a scroll
down the whole page and back at ~3600 pt/s, plan picks.

- **Rows are made once the scroll stops** (`RowBuildPacer.scrollRest`,
  0.15 s after the last wheel event), nearest the screen first; nothing is
  made or let go while the operator scrolls. A glide to a pick still builds
  where it lands.
- **A row not built shows its tiles' pictures** (`TileStills`): each tile
  drawn with nothing live, next or selected on it (`ImageRenderer`), while
  the page is still, three times (at once, 1.5 s and 8 s later, in case its
  pictures were still loading), kept by deck stamp, tile size and look up
  to 768 MB. One image per cell costs the page next to nothing; the rings
  and LIVE tag come back as the row is built when the scroll stops.
- Big plan, two rounds each against 0.45.7: the scroll down's main thread
  66-68% to 34% busy, frames over 17 ms 111-117 to 15-16, over 33 ms
  45-47 to 2-4 (the way back up the same); fires the same; plan picks'
  work 2137-2208 to 2455-2476 ms (the pictures being drawn between picks).
- **Nothing answers the pointer while the page scrolls** (0.45.9-0.45.10).
  The perf scroll above has no pointer; on the booth, real wheel events
  over the page made 40% of a fast scroll's main thread hit-testing:
  routing each wheel event, hover and the cursor asked what was under the
  still pointer several times a frame, and every built tile (its hover for
  the + button, its drag source, an AppKit view of its own) answered. The
  picture rows are out of hit-testing for good, and the whole page while
  the operator scrolls (`PageScrolling`, until 0.12 s after the last wheel
  event; a click ends it).
- **An AppKit view does that, not SwiftUI** (`PageScrollShield`, over the
  page: it takes the hit-test while the page scrolls, is not there
  otherwise, and wheel events pass up from it to the scroll view). The gate
  was `allowsHitTesting(!active)` on the page. Flipping it as each flick
  started changed every view on the page, and until the flick ended every
  text and symbol already on it was drawn again each frame: ~49,000 layer
  draws in ten flicks, ~100 of them new. `PageScrolling` is not observed, so
  a flick starting or stopping re-runs no view.
  `scripts/perf/flickscroll.sh <label>` measures it: flicks of about a
  screen with short pauses, as an operator looks for a slide, which one long
  wheel run does not show (`MXU_PERF_FLICKS=10 MXU_PERF_STILL=2` for a
  one-minute run). Big plan, booth layout, two rounds each, old and new
  taking turns, the full run against 0.45.69:

  | | 0.45.69 | with the shield |
  |---|---|---|
  | main thread, down / up | 62-66% / 63% | 36% / 36% |
  | stretches over 33 ms, down / up | 102-105 / 80-90 | 16-21 / 15-18 |
  | frames over 50 ms, down / up | 44-69 / 46-61 | 4-6 / 4-9 |
  | longest busy stretch, down / up | 495-612 / 604-638 ms | 67-88 / 96-110 ms |

  (Stretches are the analyzer's, work with no idle in it; frames are single
  layer commits in the trace.) `longscroll.sh` the same way: down 74% to
  42%, up 73-74% to 42-48%, longest stretch 753-1043 to 110-142 ms down and
  465-928 to 161-340 ms up; fires and plan picks the same.
- **Scrolling right after a launch gains less.** The one-minute run starts
  2 s after the page opens instead of 15 s, probably before most pictures
  are drawn (not traced further): against 0.45.68, 82-84% to 60-63% busy, frames
  over 50 ms 41-49 to 8-12, longest stretch 577-939 to 195-447 ms, but
  stretches over 33 ms did not drop (36-49 to 45-51). What is left is spread
  over SwiftUI's updates, layout and hit-testing with no one large part; the
  longest stretches are rows being built once a flick stops.
- **With song sections** (order pills under each title; a library built with
  `MXU_PERF_SONGS=1`), the one-minute run, two rounds each, down / up:
  0.45.68 79% / 77-78% busy, 0.45.69 86-87% / 88-89%, 0.45.69 with the
  shield 50% / 49%; frames over 50 ms 35-36 / 37-40, 56 / 48-61, 7-10 /
  8-11; longest stretch 618-740 / 590-676, 804-1275 / 921-946, 146 /
  160-196 ms. So 0.45.69 made this scroll heavier on its own (which of its
  changes was not traced), and the shield more than wins it back.
- **Looked at and not the cause** of the stop-and-go lag, each switched off
  in a trial build (one run each): the stuck header with its glass and
  springs (down 18.4 to 17.0 s of work, up 18.0 to 17.7) and the plan
  list's selection following the scroll (7.7 to 7.3 s, 8.0 to 7.6).
- **Tried and not kept:** every row built ahead while still, none let go,
  far rows out of hit-testing. SwiftUI then updated all ~990 tiles' display
  items each scroll frame: 85-92% busy and frames of 0.5-3 s. The page has
  to hold few live tiles; the rest are pictures.

## Drawing

Metal specifics (command buffers, feeds, validation): `docs/metal.md`.

- Docked screen previews draw at 15 fps; floating panels at 10.
- A material, glass or shadow that isn't showing is left out of the tree, not
  drawn at opacity 0: each still costs a blur or an offscreen pass every frame
  the live previews under it change (`PanelSurface`).

## Measuring

The sandboxed check (`apps/mac/scripts/perf/run.sh <commit>`) builds a commit,
runs it against its own 302-song library with no network, and compares with
`scripts/perf/baseline.json`. On the booth Mac: **Help › Save Performance
Report…**, the breadcrumbs (`perf.pass`, `perf.hitch`, `perf.pulse`) and
`sample Screens 10` while reproducing.

On the booth Mac with Screens live, `run.sh` would quit it: stage with
`MXU_PERF_BUILD_ONLY=1 run.sh <commit>`, build the library once with
`scripts/perf/library.sh <label>`, then `scripts/perf/volunteer.sh <label>`
(clicks, idle, scrolls, plan picks) and `scripts/perf/edit-storm.sh
<label>` (drops into a growing deck). Both run the staged build in its own
sandbox home beside the live one, which keeps its screens and outputs. For
the live app itself, `xcrun xctrace record --template 'Time Profiler'
--attach <pid> --time-limit 20s` reads it without the pauses `sample`
causes (each `sample` showed up as a 0.5-1.2 s `perf.pass`).

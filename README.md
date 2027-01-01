# Reader Kit

Shared HarmonyOS reader integration for NextN, NextE and Koma. Ordinary Shared
routing and retained Legacy fallback belong to each host, not to this package.
Koma ordinary opens now honor its saved reader implementation preference; its
Shared route and retained Legacy fallback remain host-owned. A common package revision does not establish
host reachability, full replacement, all-provider coverage or performance.
Runtime acceptance belongs to the active host work order and its bound receipts.

## Consumer contract

This is the common ownership boundary for all three consumers. Host agent
guides add their own data, product and device rules; they must not substitute
three different lifecycle implementations for a shared invariant.

| Owner | Responsibility |
| --- | --- |
| `reader-core` | Catalog/session identity, display mapping, canonical observed position, request generations and bounded resource demand |
| `reader-ui` | Shared reading surface, paged/continuous presentation, image/gesture arbitration, chrome and thumbnail rail, current loading/failure presentation |
| Host adapters | Source/network/local/archive access, cache/download services, request cancellation capability and source-specific failures |
| Host application | Existing menus/settings semantics, preference/progress persistence, chapter preparation, media/processed-image actions, navigation and system-window ownership |
| Host root transition | Valid source claim, source-to-target thumbnail flight, current return-target measurement and source restoration |


Hosts may disable real-time control blur with `ReaderChromeAppearance.disableControlBlur`.
Toolbar, page loading and retry colors retain their alpha. Layout and input stay unchanged.
A host supplying `resolveMenuOptions` owns the menu material in all modes and must
preserve placement and visibility callbacks. Omitted options keep the current
glass and blur behavior. The optional `applyInformationDialogSurface` hook only
styles the image information card. The native dialog uses its original defaults
when the hook is absent. ReaderSurface owns the content, action and dismissal.
These choices never apply to image processing or the canvas.

Passive reading overlays can reuse the page number's outlined text through
`ReaderStatusText`. A host can match its page number to a companion overlay
using `ReaderSurface.pageNumberFontSize`, whose default remains 14 vp.
A companion bottom row can use `READER_PERSISTENT_STATUS_BOTTOM_MARGIN_VP`
and supply its height as `ReaderSurface.pageStatusAlignmentHeight`. The
labels then share a center line and the HD hit target keeps its full size.

Host overflow actions may provide a compact badge with their own label and
colors. The badge only changes the row label presentation. Grouping, checked
state and stale navigation guards still follow the original action contract.

File-backed border decoding, packed RGBA export, content fingerprinting and bounded
crop caching belong to `ReaderFileCropService` in reader-ui; strength-aware pure
detection and source-size bounds belong to reader-core. Hosts provide retained
files/asset identities and their existing strength preference. The host crop model
and service exports are compatibility names only, including retained Legacy paths.
Both detectors share the same scan and retention bounds in reader-core.
Their sampling rules and the existing strength mapping stay independent.
Double-tap zoom uses one animation duration and gesture-lock delay across
paged and continuous layouts. Other animation durations belong to the
components that own their respective transitions.

The host may hide the persistent HD badge independently of the toolbar.
Both the canvas and toolbar still use the same enhancement and gesture state.
Switching enhancement on the same page keeps the zoom and pan so readers can
compare the same detail. The retained image owns that view during decode.
Navigation, explicit reload and manual reset keep their existing reset behavior.

Temporarily hiding an enhanced image keeps its completed recipe within the
current resource window. Restoring that recipe does not restart enhancement.
The native slot can reuse the same page's previously displayed default file
until a reload or an identity change invalidates it. Current preparation
priority follows the selected page as the user navigates.
The original `ReaderFileCropSource` API retains its prior conservative policy;
explicit host strengths retain their existing thresholds and 1-based Legacy seam
semantics. Pixel buffer rows use `width * 4`, never native allocation stride.

Reader HDR brightening is opt-in through `ReaderImageEffects`. Hosts own the
settings and declare `ohos.permission.HDR_BRIGHTNESS`. The selected SDR page
blends to a fixed 1.5× HDR image after it has been displayed. Keep the SDR image
under the native opacity animation until the HDR image is opaque. The same
logical page retains the blend when its processed image replaces the original.
The native original owns loading, geometry, media actions and fallback throughout. See the
[shared HDR image](reader-ui/src/main/ets/ReaderHdrImage.ets).

Hosts own paper presets, black-on-transparent fiber assets and strength. Set
`ReaderImageEffects.paperTexture` and keep `paperTextureOpacity` equal to the
normalized `strength` passed to `applyReaderPaperTone(effects, tone, strength)`.
At zero, set both to zero so full-screen fibers switch off without falling
back to per-image fibers.

The helper stores the quantized RGB bytes in `paperToneChannels` as the single
source for the opaque `paperToneColor` and the normal and inverted SDR/HDR
filters. A missing or invalid tone or nonpositive strength clears the channels,
color and `paperColorFilter` together. `resolvePaperToneChannels(tone, strength)`
treats non-finite channels as zero, clamps RGB to 0–255 and strength to 0–1,
then rounds each interpolated channel once. Use the same bytes for manual
pairing so a white page edge matches a white canvas. If a manually supplied
color has no channels and cannot be resolved, the page keeps the host filter
and applies inversion on the outer image layer.

`usesFullscreenPaperTexture(effects)` selects the default full-screen path in
`ReaderSurface` when a texture, positive opacity and `paperToneColor` are all
present. Only the static canvas uses offscreen MODULATE for paper. Its host
color resource stays theme-aware and black stays black. Page inversion precedes
paper tone, then grayscale applies to both page and canvas. Tint and dimming
remain page-local. Fibers are drawn after these effects, once per visible pixel,
including margins and gaps. A second pass over a retained image or HDR layer
would darken the texture. Both layouts draw inside `rkit-image-focus-source`
so the long-press snapshot includes the visible fibers and excludes catalog
errors, host status, tap zones and chrome.

The grid repeats every `READER_PAPER_TEXTURE_TILE_SIZE` (192 vp before zoom).
Each Swiper item covers its native slot and trailing item space. With split
halves in the same Swiper, native spacing is zero. Each translating cell
fills only its own displacement at the seam and offsets the grid by the
same amount. Clearing the turn leaves flush sheets. Complementary halves
of one split page never separate.
The grid follows the row's scale, layout anchor and pan. When a spread mixes
orientations, split the grid at the transformed cell boundary and rotate
only the wide page's fibers inside the row transform.

Each continuous List row carries its image, webtoon margins and trailing
gap on one grid. Adjacent rows use the same tile phase at rest.
Reflow joins strips in both directions from the locked
or first visible key so earlier estimates and chapter changes cannot move
its fibers. Cell notices and failures sit below fibers. The raised image
takes over the area it covers from neighbouring rows during zoom.
The List retains its native spacing, measured
row sizes and scroll coordinates. Only an empty or unmeasured container
uses placeholder paper. Never overlay a stationary texture on a live page.
Paper takes no input and never changes image requests, storage, processing
or export.

Hosts omitting `paperToneColor` retain per-image fibers with their original
crop, rotation, zoom and inversion behavior. A missing texture or nonpositive
opacity disables fibers. Standalone consumers that draw their own texture
should omit the kit texture to avoid double coverage.

Before a product edit, recover the existing user behavior independently of the
patch, then trace the changed owner, callers, writers, async callbacks, parent
and sibling state, every applicable consumer, and the retained Legacy route.
Record direct/indirect exposure or a concrete reason for being unaffected.
Source-mapped cause and impact precede implementation. Build/runtime evidence
follows the coherent change; do not adjust behavior through repeated test runs.

In continuous mode a new original's successful presentation and measured
dimensions belong to the same snapshot. The native List consumes them together.
Only visible-position observation advances reading progress. Native rows publish
their own drawable and dimensions. An asset update for another row can leave
the current row's properties untouched. Continuous visibility validates the
current slot and request directly so progress sampling can keep exact offsets
without copying the render frame. Vertical is the default continuous axis for
existing hosts. Horizontal continuous uses the same
native List and source order, fits page height to the viewport, and lets layout
direction place the leading edge without reversing page indices or chapter order. Its chapter/policy
check can use `displayPolicyForUnit` without rebuilding the render window.
A host may supply a width ratio and explicit turn distance for vertical
continuous reading. The native List retains the whole viewport for gestures and
owns the image geometry, decode width and reflow. An applied width change keeps
the visible row and its source-image position. Other callers retain full width
and the three-quarter viewport step.

A host can opt file-backed JPEG originals into shared-memory decoding for
continuous reading. Koma uses this for local ZIP/CBZ pages after its JPEG
hardware decoder was found to delay RenderService. The image leaf still owns
fit and full-resolution zoom tiers, decode and display receipts, and fallback
to the native file source. The shared PixelMap uses the measured viewport pixel
density at fit scale so large JPEGs can avoid a jump to the next native decode
tier and the associated GPU texture allocation. Decode is bounded to one in-flight original, and
rows that leave the cache window discard their pending pixels. The source
file stays available for the existing image operations. In fit-optimized
single-page and spread layouts, the same file-backed JPEG opt-in asks the
native Image for each whole, unrotated, uncropped page's measured display
pixels at normal zoom. Magnification still requests the original pixels.
Continuous zoom starts an animation transaction only on double tap. Loading
and direct gesture transforms apply without opening a layout transaction.
Loading feedback is display-only and never owns input. The catalog canvas
routes taps before pages exist; chrome does not wait for a catalog, decoded
image, or page geometry. With a page map, navigation can leave a pending or
failed image; only zoom requires displayed pixels. An explicit navigation
intent cancels a pending entry-geometry wait. Continuous tap arbitration belongs to the row/navigation identity;
an image request becoming ready cannot cancel a pending chrome tap. Entry
positioning gates automatic positioning and zoom, not explicit chrome/navigation.
A catalog failure still exposes reader chrome from its own surface. Retry
stays a separate action, and host settings remain accessible without pages.

The following are existing preservation requirements, not new feature work:

- With a valid thumbnail claim, retain the host root flight. Without it, retain
  the ordinary system entry. Never open fullscreen first and then imitate the
  flight inside Reader, wait for a second thumbnail capture before departure,
  or let a child writer change source system-bar visibility/colors early.
- Motion completion and original-image readiness are different states. Retain
  the current thumbnail/image and its loading backdrop while the same request
  is pending; canceling motion does not mean decode/presentation is complete.
  Loading feedback belongs to current request identity, not a retired callback.
  Real byte counts drive the percentage during transfer. When all bytes have
  arrived, the existing stage label and indeterminate bar describe the wait for
  preparation and decode. The image owner still ends feedback at presentation.
  A low-resolution opening thumbnail is a preview, not a readable original: it
  retains the existing loading indicator/backdrop until this original is ready.
  A matching decode is insufficient while the entry still hides that original.
  Its existing reveal commit exposes the original and retires feedback together.
  When native dimensions are published before a continuous row receives them,
  its matching later metadata must complete the pending decode even if physical
  rounding leaves the row geometry unchanged. Presentation deduplication must
  not strand that native receipt or manufacture a new decode from a URI alone.
  Core may retain a displayed resource across a mode switch; a new native
  viewport still waits for its own matching decode before ending this feedback.
  The retained in-place replacement branch keeps already readable pixels.
  A matching native decode may expose the original before the composed-frame
  receipt. Forward that exact slot/request to core before revealing pixels;
  retain its lease across a fast enhancement handoff without advancing read progress.
  If a cached derivative supersedes an undecoded replacement, keep the last
  actually presented lease and request epoch until the final candidate presents;
  an undecoded candidate must not become the fallback or discard it. This also
  preserves the separate native candidate site when both files have the same URI.
  Before a newly mounted pager reports its real dimensions, that same feedback
  belongs to the full viewport; measured page cells take it over after layout.
  Plain loading bars, tracks and labels use the host loading ink (defaulting to
  its canvas foreground) in both paged and continuous leaves. Feedback over retained entry pixels keeps its
  established dark panel and light ink; canvas colors do not override that panel.
- Toolbar reveal has two required cases: when the current native status-bar
  show operation applies, finish that operation before painting the toolbar;
  when status-bar control is absent or unsupported, keep the toolbar usable.
  The Window setter Promise is only an acceptance receipt, not completion of
  visibility (Huawei Window API). In a same-size main
  window that has actually supplied a status area, the common controller waits
  for its native area signal, then Surface commits after the render boundary.
  Zero/unknown-area and floating windows do not require that signal; unsupported
  reads/listeners and a finite missing-signal failure also leave chrome usable.
  The native write queue must remain free for hide/close while this wait is pending.
  Never gate on the host's `topInset > 0`, cache a height for placement, add a
  success delay, or restore host-specific preparation callbacks.
  Cancellation, another toggle,
  close and background retire a pending reveal. A fix for either case must
  preserve the other; synchronous-commit assertions cannot replace this contract.
- Host chrome appearance preserves its established title, geometry, and control
  order. Restoring one host must leave the shared default appearance unchanged;
  appearance parameters cannot change reading policy or action ownership.
- Enhancement status preserves its host-owned processing/applied/temporary-off
  states and toggle. Idle uses the shallow neutral base; processing/applied use
  a 40%-opaque theme fill with black/white ink selected for contrast. A dark accent
  must not be painted as status ink on a dark translucent background; readability
  must hold across themes and underlying comic colors without changing processing.
- Keep one canonical value for a setting. The row label, menu check, bottom
  control and adopted session behavior must project that value. Shared routing
  must preserve existing button/menu semantics, options and live updates.
- Page selection updates local observed state. Retain the reading session,
  thumbnail rail, scroller and unrelated image nodes; do not key/remount an
  entire page or list by page number to obtain an update. Build the rail for a
  chapter when it is shown. Hiding it within that chapter keeps its decoded
  leases without following pages or demanding new ranges; showing it adopts
  the current position before visible following. A visible tile eases its
  layout width from the placeholder to the bounded thumbnail ratio. The image
  and page label share that width; hidden or retired tiles do not animate.
  Declarative updates
  are required; minimizing their scope does not mean prohibiting all rebuilds.
- Preload demand rolls with navigation, range, policy and unit changes; an
  initial warm window is not continuous preload. File warming accepts up to
  ten forward visual destinations. Native decoding keeps its independent
  page window. Hosts retain their own bounded cache owners.
  With next-unit warming enabled, the last few source pages can prepare the
  following unit's page list before the image budget crosses the boundary.
  A growing next-unit budget keeps its pending preparation alive. Only the
  configured page budget is spent on image warming.
  In continuous reading the native list reserves one viewport of loading space
  for a verified neighbor while its catalog is pending. The row reuses the key
  of the real page at that seam: the predecessor's final page or the successor's
  first page. The current resume page still owns the initial viewport. After
  a gesture settles in a reserved row, the seam survives late image measurements.
  The reserved row never selects a page, leases an asset or updates progress.
  Catalog failures can be retried in place.
  A host resolving legacy chapter chronology beside a readable page can call
  `refreshAdjacency()` to publish the resulting neighbors and resume lookahead;
  this must retain the current anchor, native topology and decoded images.
- Crop on/off reuses ready enhanced/translated recipes. Model/translation
  identity and detector revision still invalidate their prepared results.
- Paged reading projects host-verified neighboring chapters into the same native
  Swiper. Its render index/keys are separate from the selected chapter's local
  display index/count; every frame keeps its real unit/page identity. A boundary
  swipe or tap promotes that prepared chapter without reopening/releasing its
  decoded slots. Native chapter insertion publishes its full count in one
  dataset operation and preserves visible keys; processing/transport
  still follow their own bounded demand and a cached decode cannot write progress.
  A press alone cannot select a page. Native swipes accept only the stable
  target of their Swiper animation; controller commands name their own target.
  A matching change consumes that turn once. An already claimed turn can
  finish across a newer press, and the new swipe must claim its own target.
  Paged spacing defaults to zero. Native Swiper spacing separates turns,
  except when split halves occur in the pager. Those halves must meet without
  a gap, so only other seams move outward. Within a spread, split columns
  use the host gap and joined columns always meet.
  Spread pairing and split-page decisions remain chapter-local. Hosts without
  verified adjacent-unit preparation retain their original optional capability.
  The optional forward-boundary event comes from an explicit turn beyond the
  native edge with no resolved successor. The host confirms whether the chapter
  order is complete before showing end-of-reading feedback. Catalog warmup,
  retry, and automatic reading keep their separate behavior.
- Continuous reading presents verified adjacent chapters in one stable List.
  Rows retain their real unit/page identity; append/prepend uses incremental data
  notifications and preserves the visible key/offset. Native leases stay bounded
  to the visible range and immediate neighbors; file/processing lookahead keeps
  its separate budget. A real drawable observation alone advances the current
  chapter/progress. Do not reopen the chapter or remount the List on crossing.
  Discovered row identities and geometry stay for that reading session: deleting
  unmeasured rows before the viewport changes ArkUI's offset estimate. Retaining
  this metadata does not retain distant native images or processing leases.
  At normal zoom, an enhanced row chooses its decode size from the measured
  List width and allocated row height, with enough source pixels for the
  visible image. The HDR overlay uses that same decode tier at reading scale.
  Zoom requests full resolution and keeps the native image as fallback when
  the full HDR overlay exceeds its existing pixel budget.
  Webtoon position follows measured page ends (falling back to the tall page
  crossing the viewport top); native decoded-pixel receipts still gate progress.
  A short page ending on the viewport edge remains complete after separate
  vp conversions of its start, size and viewport. Keep even a one-pixel
  overhang incomplete on either axis, including right-to-left reading.
  An explicit seek retains its selected visible page until user scrolling takes over.
  Measure the continuous viewport before creating the first List, so its
  initial index and cell heights use real geometry rather than an arithmetic
  sentinel. Later sizes retain the native List/scroller and position correction.
  On ordinary entry, a guessed anchor height cannot reveal neighboring pixels.
  Neighbors still decode and report dimensions; the existing loading feedback
  remains until the original anchor row has its real allocated height, reaches
  a terminal state, or gives up the anchor to user scrolling or navigation.
  Continuous row height, native image allocation and position calculations share
  one physical-pixel-aligned size. Independent aspect-ratio/percentage layout
  must not give parent and drawable different rounded edges. Do not inflate or
  overlap images to cover the resulting seam; paged geometry stays separate.
  Explicit taps and hardware next/previous commands scroll this same native
  viewport with the same reading overlap. The host animation preference selects
  native smooth or immediate scrolling. Slider/thumbnail seeks still address
  pages, and automatic-reading dwell retains its existing per-item contract.
- The thumbnail rail requests the visible range and one neighbor on each side.
  A short return gesture reuses ready thumbnail leases in a bounded surrounding
  range. Retention does not request unseen thumbnails. Closing the rail owner
  or replacing its chapter releases those leases independently of body images.
  Thumbnail results update only their own tiles. Standalone thumbnails present
  as cover-fitted images without the geometry and visibility callbacks of a body page.
- Close/background/unit replacement retire stale demand and callbacks. Return
  restores the source window and measures the current target; entry-time
  geometry cannot stand in for the current target after layout changes.
- Display effects are optional presentation. Only full-screen paper extends
  across the canvas as described above. Tint blending, grayscale, inversion and
  dimming never mutate prepared files or loading/chrome/status siblings. Host
  preferences and window brightness remain host-owned. All effects default to off.
- A consumer-specific capability remains optional. A host without chapter,
  processed-image or media support does not gain placeholder product actions.
  Reuse existing leaves/adapters; do not copy a complete app into the Kit.
  Hosts retain manual resume semantics and authorize automatic continuation
  from their own verified sequence; a manual catalog fallback is not automatic authorization.
- Sharing from the native More menu waits for its real disappearance before
  notifying the media action. Dismissal alone does not share; inactive/disposed
  chrome or a changed chapter, topology or navigation cancels the pending action.
  Hosts using the separate share button keep their existing direct action.
- `ReaderSurface.imageLongPressEnabled` defaults to true. Disabling it in
  compact mode cancels image holds, feedback, pending captures and the popup.
  The outer gesture owners keep taps, scrolling and zoom. Native Image drag
  previews are also disabled. More → Image actions
  and the HD control remain independently available.
- Each native More or long-press popup owns its callbacks until that presentation
  closes. A long press keeps the exact displayed image for its whole lifetime.
  When the image becomes invalid or the popup closes, queued clicks are discarded
  even if another popup has already opened. The ordinary More menu still uses
  the current display, including its left/right choices in spread mode.
- Hosts may opt into the pressed-page focus and native context menu. A stable
  hold gently contracts only the image before the existing long-press
  recognizer fires. The native menu's appearance triggers its system haptic
  request, the visible image's lift and the host backdrop blur together. Move,
  extra touch and early release clear the preparation without taking a
  snapshot. After recognition the displayed leaf stays pressed until the native
  menu appears, including when the finger lifts while pixels are being read.
  Dismissal settles the focus back to the original reading bounds. A new
  reader touch can act during that return. Automatic movement still waits
  until the focus has settled. The focus backdrop radius is 24 vp, converted
  once per presentation to the px expected by ArkUI foreground blur. It applies
  to the reader scene while focus is active and follows the host's blur switch.
  Reading geometry, gestures and spread-side choices keep their existing owners.

Validate every exposed behavior in one declared complete user interval, from
its source state through return. A visible missing background, premature
fullscreen/color change, black frame, wrong menu state, stale selection or
broken return rejects that required row even if the target image eventually
appears. One host's success does not accept another host's adapter. Compile all
consumers of a changed shared API; assess actual affected runtime paths without
rerunning unrelated frozen paths. Source/build, installation, named runtime
acceptance, full replacement and performance are separate conclusions.

Frozen evidence is bounded by its actual route/version/environment/dependencies.
A narrow impact review remains necessary after an indirect dependency change.
Unhit branches stay unaccepted. Do not force delays, mutate caches or sweep
input timings to manufacture those branches, or report movie FPS as app FPS.

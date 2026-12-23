# Kynetix Design System: "Graphite Ember"

One import (`lib/config/app_theme.dart`) gives you tokens, motion, surfaces, transitions and animated primitives. **The code is the source of truth**: this file describes `app_theme.dart` and `lib/ui/` as they are. The rules here sit alongside `docs/UI_UX_PRINCIPLES.md`; when they conflict, the stricter rule wins.

## Concept
Kynetix is a coach for Indian gym-goers who track roti, dal, paneer and their lifts. The look is **Graphite Ember**: three colours per theme (ground, ink, one warm accent), with two data colours that each mean exactly one thing.

| Role | Graphite (dark) | Paper (light) | Token |
|---|---|---|---|
| Ground (page) | Graphite `#0B0B0C` | Paper `#F4F3EF` | `KColor.bg` |
| Ink (text, primary buttons) | Bone `#F2F1EC` | Ink `#151515` | `KColor.ink` / `KColor.fg` |
| The one accent | Ember `#FF6A3D` | Burnt ember `#B8401A` | `KColor.ember` |
| Protein, and only protein | Sage `#79D49B` | Fern `#1E7A4C` | `KColor.protein` |
| A day that met its targets, and nothing else | Brass `#E0B65C` | Deep brass `#8E6A12` | `KColor.goal` |

- **Dark first.** Everyone starts in Graphite. `KThemeController` holds System / Light / Dark (pref `ui_theme_mode_v2`; only an explicit v1 Light pick carries over) and `KThemeScope` applies it, so Settings > Appearance can switch it live.
- **Ember means one thing at a time on a small part of the screen:** calories, the log action (the round "+" and ember buttons), and what needs attention. It covers well under 10% of any screen.
- **Ink does the work.** Primary buttons, selected chips and segments, switches and the open dock tab are ink (`KShade.convex(KColor.ink)` with `KColor.onInk` on top).
- **Everything else is a mix of ground and ink:** surfaces, hairlines, secondary text and the data tints for carbs, fat and fiber (`KColor.carbs` is ember softened toward the ground; `KColor.fat` and `KColor.fiber` are ink set back). No fourth hue.
- **Legacy names resolve into the palette** so old call sites stay in it: `green` and `success` are ink; `violet`, `cyan`, `saffron`, `danger` and `warning` are ember; `blue` is a neutral mid tone. `KColor.tabAccent(i)`, `KColor.train` and `KColor.kyno` therefore all resolve to ember; there are no per-tab accents.
- **Colour is never the only signal.** Pair it with an icon, a word, a fill or a shape (see the strength standard card: ember for the reached tier, ink for passed tiers, an empty track ahead, plus the tier's name).
- **No glow, no neon.** `KShadow.glow` draws nothing, rings are flat, the aurora paints nothing on Graphite (`auroraStrength` is 0).

## Theming (both themes are first-class)
- `KColor.*`, `KText.*`, `KGradient.*`, `KShade.*` and `KShadow.*` are **getters** that read the active `KPalette`.
- **Never freeze a theme value.** Don't put a theme value in a `const` expression, a `static final`, a top-level `final`, a `late final` State field, or a constructor default. Read it in `build`, or use a getter. For a nullable parameter: `final Color? _c; Color get c => _c ?? KColor.ink;`.
- **Hairlines and overlays:** `KColor.fg.withValues(alpha: …)` (bone on Graphite, ink on Paper). Never `Colors.white.withValues` or `Colors.black.withValues` for overlays.
- **On fills:** `KColor.onAccent` on ember, `KColor.onInk` on ink. `Colors.white` only on a fixed saturated fill.
- **Branching:** `KColor.isDark` is for the rare value that must differ between themes, such as a shadow strength or an image.
- **Always-dark surfaces** (the barcode camera, the birthday party, the brand intro) read `KPalette.dark` or the brand constants `kBrandGraphite` / `kBrandBone` / `kBrandEmber` (`lib/ui/k_brand_intro.dart`) directly, never the active theme, and never raw hex.

## Tokens
- **Surfaces:** `bg` (the page), `surface` (sheets, bars), `card` (cards), `cardHigh` (raised, pressed, placeholder), `inset` (a recessed tray inside a card), `border` and `divider`, `track` (unfilled rings, bars, sliders and progress), `scrim` (the dim behind sheets and dialogs).
  - Graphite: surface `#111112`, card `#161617`, cardHigh `#1F1F20`, border `#2B2B2C`, divider `#202021`, track `#323234` (1.41:1 on card: an empty ring still reads), scrim 60% black.
  - Paper: surface `#F9F8F5`, card `#FFFFFF`, cardHigh `#EBEAE5`, border `#E0DFD9`, divider `#E8E7E1`, track `#DFDED8` (1.35:1 on card), scrim 45% black.
  - One scrim pair for sheets and dialogs (`KColor.scrim` / `KPalette.scrim`, the figure-and-ground rule); `KRing`, `KBar`, the slider and linear progress default to `KColor.track`.
- **Text:** `textPrimary`, `textSecondary`, `textMuted`, `textDisabled`, plus `onAccent` and `onInk`.
- **Type (bundled, SIL OFL, licences on the in-app licence page):**
  - **Inter** (`KText.family`) for everything you read.
  - **Inter Tight** (`KText.displayFace`) for `display` (32), `h1` (25), `h2` (19) and the numbers `numDisplay` (36) and `numMedium` (22). Tight tracking at display sizes.
  - **Bricolage Grotesque** (`KText.brandFace`) is the wordmark face only (Shear wordmark, share-card and birthday headlines in `KShearText`). Never a reading headline.
  - Inter styles: `h3` (15), `body` (14), `bodyMedium` (14), `caption` (12), `label` (11.5), `numSmall` (13). Weights stop at 700.
  - Numbers use tabular figures (`numDisplay/numMedium/numSmall`).
  - Use `KText.x.copyWith(...)`. In a raw `TextStyle`, add `fontFamily: KText.family`.
  - **Sentence case.** No ALL-CAPS labels and no `letterSpacing` wider than 1.0. Exceptions: strings that tests pin, and `KShearText` headlines, whose cut is drawn through capitals.
- **Spacing:** `KSpacing.xs 4 · sm 8 · md 12 · lg 16 · xl 20 · xxl 24 · xxxl 32`, page padding `p 20`. Scrollable tab roots end with `KSpacing.dockClearance` (112) plus the bottom inset.
- **Radius follows hierarchy:** `KRadius.xs 8` tags, `sm 12` chips and inputs, `md 16` objects in a list, `lg 22` standalone objects (a meal card, a product), `xl 28` sheets and the dock, `pill` buttons and the dock island. Don't give everything the same curve.
- **Icons:** `KIcons.sm 16 · md 20 · lg 24` (see Icon language).
- **Depth (`KShade`, `KShadow`):** one light above the screen, shades of the palette's own tones, pure black shadows, never a glow.
  - Elevation ladder: page ground < sunken (`KShade.sunken`, `KShade.field` for inputs and segmented tracks, `KShade.well`) < card (`KCard`, `KShade.surface`, `KShadow.card`) < lifted control (`KShade.convex` + `KShadow.lifted`: KButton, the open dock tab, selected segments and days, Ask Kyno) < floating chrome (`KShadow.float`: the dock, the log button, toasts).
  - Solid fills that act as controls use `KShade.convex(colour)`, not a flat colour. Dimmed or disabled controls stay flat with no shadow.
  - Ring and bar tracks are grooves (`KShade.groove`): on Graphite the top lip is never darker than the track and the floor catches a little light; on Paper the lip shades the top.
  - Hue never carries depth: no coloured shadows.
  - Skip shadows on elements repeated by the dozen (heatmap cells, grids) and on translucent fills.

## Motion (`KMotion`)
- **Durations:** `instant 90 · quick 160 · standard 280 · emphasized 460 · slow 720`, plus roles `press 120` (finger down), `tap 70` (the press-in a quick tap plays, the dock's tab press), `tab 140` (tab switch, opacity only, under the 150 ms ceiling), `page 300`, `stagger 55`, `celebrate 1400`, and `sheetDuration 300` / `sheetExitDuration 240`. Things the user waits on stay at quick to standard. The shared primitives use tokens, not raw milliseconds: toasts use standard in / quick out / instant when replaced; KButton's success and the drawn check use standard; KShake and ticking text use standard; the odometer uses emphasized.
- **Zero durations jump.** `KMotion.of` returns `Duration.zero` when animations are off, and Flutter's scroll and page animations (`ScrollController.animateTo`, `PageController.animateToPage`, `nextPage`, `previousPage`) cannot take zero: debug asserts, release throws `LateInitializationError` from inside `DrivenScrollActivity`. Check for zero and `jumpTo` / `jumpToPage` instead, as every pager does (the calendar arrows crashed this way through 1.2.0). `AnimationController` and `Scrollable.ensureVisible` handle zero themselves.
- **Curves:** `easeOut` is the default for anything that enters, responds to a finger or settles (also tab re-tap scroll-to-top, within 300 ms); `emphasizedCurve` for large reveals; `accelerate` for things leaving. Back runs its own curves (see Routes). `overshoot` and `spring` are for celebrations only. Springs: `pressSpring` (release), `sheetSpring` (damping ratio 0.85, settles in ~300 ms; its 0.6% overshoot is clamped by `sheetCurve`), the dock pill and KSegmented thumb (stiffness 380, keep their velocity when retargeted).
- **Gating:**
  - Wrap every duration in `KMotion.of(context, d)`; it collapses to zero under reduced motion, so the end state shows at once.
  - Endless loops only run when `KMotion.ambientAllowed(context)` is true, and stop when their route is not showing.
- **Entrances:** one `KReveal` / `kStagger` entrance per screen. Defaults: 12 px rise over standard, 55 ms apart, only the first six items wait (index cap 5), so a cascade lands in ~0.55 s.
- **Press:** wrap custom tap targets in `Pressable(semanticLabel: …)`: squash on finger-down, spring release. A quick tap in a scroll view (down and up together) still shows a 70 ms press-in; under reduced motion the press is a 6% foreground tint in the target's `borderRadius`, no movement.
- **Routes:** default is the shared-axis transition (`kPageTransitions`): the new page arrives with its page colour, so the page under it is seen drifting away and back. Back uses its own curves, fixed per run (`easeOut.flipped`; the leaving page is gone by halfway, the page underneath back within 60%), so a pop moves from its first frame. `kRiseRoute` for editors and anything that closes with an X (its curves are fixed per run too); `kFadeThroughRoute` for context switches.
- **Back gestures:** a finger from the leading edge scrubs the transition 1:1 and commits past 35% or on a fling. An Android 14+ system back swipe shows Android's preview (page shrinks toward 90%, moves up to width / 20 - 8 with the finger, corners to 28, page below fully opaque), commits from where the finger let go and cancels back. `MainActivity` forwards the gesture's progress (`PredictiveBackFlutterFragment`), since `FlutterFragment` alone only reports the final press.
- **Theme switch:** the old frame splits along the Shear cut at the height of the last touch, top half out left, bottom half out right (emphasized); instant under reduced motion.
- **Numbers:** `KRollingNumber` rolls every changed digit the way the number moved (a strip of 0-9 twice, so 9 to 0 going up is one step) and scales with the user's text size (no FittedBox): in a slot too narrow for the full scale it grows as far as the slot allows, never below its normal size, and overhangs rather than breaking the layout if even that doesn't fit. Give hero numbers room at large text. `KAnimatedCount` shows its value on first mount, counts from what is on screen on a change (standard) and gives screen readers the settled value only.
- **Waiting and failing:** `KSkeletonSwitcher` waits 200 ms before a skeleton, keeps one up at least 400 ms and eases the height. `KErrorCard` appears like any card; it shakes only with `shake: true` (a retry the user tapped that failed again). `KSuccessPill` takes a zero `hold` and finishes at once on a tap or back.

## Haptics (`KHaptics`)
- Call sites name the event, never the intensity: `select` and `tap` (selection click), `commit` and `reject` (light), `success` (medium), `milestone` (heavy, genuine milestones only), `restOver` (three heavy pulses when a rest timer ends; returns the pending pulses so the caller can cancel them).
- Fire once, on the commit frame. Never from an animation listener, never per frame, never `heavyImpact` for an error.
- **One gate:** `KHaptics.enabled` is the device-wide **Settings > Appearance > Haptics** switch (pref `ui_haptics_enabled_v1`, loaded before the first frame in `main.dart`). App code never calls `HapticFeedback` directly. Material widgets that buzz on their own (a `Tooltip` or `InkWell` long press) bypass the switch, so set `enableFeedback: false` on them and fire the `KHaptics` event yourself if one is wanted.

## Icon language (`lib/ui/k_icons.dart`)
- **No emoji as UI icons.** Emoji stored in data (e.g. `QuickAddItem.emoji`, `MealSection.emoji`) stay for compatibility but are never rendered.
- One family: Material *outlined* glyphs at `KIcons.sm/md/lg`. Use the semantic constants (`KIcons.calories`, `KIcons.scan`, `KIcons.record`…) and lookups (`KIcons.meal(section)`, `KIcons.workout(type)`, `KIcons.muscle(group)`, `KIcons.food(name)`).
- Every `Icon` either has a semantic label or sits under `ExcludeSemantics`.
- **Kyno's mark** is `KynoMark` (a monochrome robot-head glyph; `outlined` for the dock). The way into Kyno is `KAskKyno`, a plain ink pill. **Kyno's character** is `KynoAvatar` (`lib/widgets/kyno_avatar.dart`); ambient motion only under `KMotion.ambientAllowed`. In the dock the mark doesn't idle (`idle: false`): it hops when Kyno's tab opens, then rests. No move overshoots.

## Editorial layout (fewer containers)
- Group with type, space and hairlines (`KHairline`; don't write a private hairline widget). Cards are for objects: a meal, a session, a product, today's fuel.
- Numbers keyed by colour use `KDotStat` / `KDotStats` ("● 201 kcal  ● 3 g protein"), not tinted pills. `KChip` is a quiet hairline tag; colour shows only in its dot or icon.
- Choices in sheets are `KOptionRow`s separated by hairlines.
- Secondary actions are `KTextAction` (underlined ink text, 48dp).
- Empty states are a sentence and an action; `KEmptyState` shows one outlined glyph, no illustration.

## Today's fuel
- `FuelLabel` (in `dashboard_screen.dart`, shared with the day screen) draws the day as two flat concentric rings (`KDabbaRings`): calories outside in ember, protein inside in the protein colour, with the calories left in the middle and one line each for calories and protein under the rings. Going over target is a second lap, not a new colour. `KDabbaRings(sealed: true)` adds the brass seal: one 1 px goal-coloured stroke across the rings at 12 o'clock for a day that met its targets, drawn in once (emphasized), instant under reduced motion.
- Totals are integers built from what the rows print (`displayKcal` / `displayProtein`), so a meal row, its section total and the dashboard always agree. Use `thousands()` from `k_format.dart` for kcal ("2,181").

## The dock (`_KDock` in `app_shell.dart`)
- A floating island with four places: Nutrition, Train, Kyno and Profile (your photo wearing today's rings).
- **The open tab is a convex ink pill with its icon and name; the other tabs are icons only.** The pill glides between tabs on a spring that keeps its speed when a second tap retargets it, and the name unrolls as it arrives. Tabs switch with a 140 ms opacity-only cross-fade.
- Scrolling down 16 px (distance since the last change of direction, so 60 and 144 Hz behave the same) shrinks the island to just the open tab (standard); scrolling up 12 px, reaching the top or a tap grows it back (tab token). Reduced motion keeps the full dock.
- Every tab is a button with a screen-reader tap action and its selected state.
- The round ember "+" beside the island is Nutrition's log action and slides away on other tabs.
- **Text size:** each name is measured at the user's text size (never clamped). The pill widens to fit it while the other icon slots keep the 48dp floor; if the name still can't fit, the pill shows the icon alone and a long press shows the name. Every tab keeps its spoken name and selected state.

## Show, then tell (pictures that carry data)
- **A chart plays once, when it is seen.** `KWhenSeen` starts it as it scrolls into view on a showing tab; at rest it schedules no frames. `KSparkline` and `kSmoothPath` are the one line style: smooth, 2 px, a wash under it, a dot where it stands now. `marks` are for a real best, and only the newest one.
- **The body is a control.** `BodyHub` on Train: tap a muscle on the drawing to read it. Recovery runs ember (tired) to ink (fresh); "This week" runs quiet to ink by sets.
- **Muscles up close.** `MuscleCrop` is the small muscle picture on cards and rows. A whole body (`MuscleBodyMap`) is for when the whole body is the point.
- **A fast sits on a clock.** `FastDial` is a 24-hour dial, midnight on top. The arc is the whole fast, ink is what is done, the dot is now. The same dial at 52 px follows a running fast on its tile.
- **Weight moved** is `totalVolume` (drop sets count) anywhere a person reads it. `totalWorkingVolume` is only for judging a lift against itself.
- **Say "estimated max", not 1RM,** in anything a person reads.

## Logging a meal
- The log sheet's three tiles (`LogMealTiles`) each play their idea once and rest.
- **An estimate is a list you nudge, not a form.** One row a food: name, `AmountStepper`, live calories and protein. The five fields open on a tap. Steps suit the unit (`nextAmount`): whole pieces, half katoris, grams that widen; at the least, minus is a bin.
- The button and saved meals step away once the words have an answer. The bar says what the meal leaves of the day.

## Medals (`KBadgeMedal`, `MedalStage`, `BadgeBook`)
- Struck metal in ink and ground tones only, lit from above. The outline is the family: milled coin (logging), hexagon (training), petals (nutrition), star (milestones).
- Open one with `openBadge`. Earned medals tilt under a finger, spin on a flick and turn over on a tap. The back has the person's name and the date. Unearned ones are engraved outlines that ink in around the rim.
- A resting medal is a cached image, so a shelf of them costs nothing to scroll.

## Sign-in film (`SignInFilm` in `lib/widgets/sign_in_film.dart`)
- The sign-in screen shows the app working instead of a photo: a typed meal becomes calories, protein and today's rings; a typed set becomes a new best. Large type is the picture, one thing moves at a time, and every hold schedules no frames.
- Its numbers come from the app (`SignInFilmScript`; `test/sign_in_film_test.dart` runs them through the food table and the one rep max formula). Change them there, never by eye.
- It holds its place while the keyboard is up, a sheet or page is on top, or the app is in the background. Under reduced motion it is one finished still. A screen reader hears one fixed sentence.
- **`accessibleNavigation` does not mean "screen reader".** Android raises it as soon as any accessibility service reads the screen: password managers, AnyDesk, TeamViewer. Use it to give more time, never to switch something off or keep something up for good.

## Kyno on its own tab
- One Kyno at a time: on a blank chat it stands on the page beside its greeting; with a conversation it sits in the header. Words share a row with it and wrap beside it. Nothing is ever drawn behind text.
- `KynoAvatar(gaze:)` points its eyes at something. The chat uses it for the cursor while you type and for the words while Kyno answers.
- `SettlingText` brings streamed words up to full ink as they arrive. It changes only paint: no layout, no semantics.

- **An answer about food ends in the diary.** `KynoLogCard` sits under it: the foods, the total and one button that already names the meal it is time for. Logged, the button becomes a drawn check with Undo, in place. The sentence, the card and the diary show the app's own numbers, never the model's (`kyno_reply.dart`). A suggestion of food never gets this card.
- Replies are written for a narrow screen: `phoneTables` turns a table that would split words into a list.

## One exercise, one history (`ExerciseTidySheet`)
- The same name joins by itself and is said once. A close name is a question with two plain answers. Every merge has a way back.
- A name that is taken is offered while it is being typed, before a second copy exists.

## Camera surfaces
- The barcode scanner is dark in both themes (camera UI): it reads `KPalette.dark` directly, sets light status-bar icons, and uses its own ink pill for "Type the code".

## Components
- **Surfaces:** `KPage(tone:)` (a pushed screen), tab roots on a transparent Scaffold, `KCard`, `KHeroSurface` (a flat lead card), `KGlass` (near-opaque chrome; real blur only with `frosted: true`, never over scrolling content or inside list items).
- **Buttons:** `KButton` (an ink pill, 56dp, with loading and success states), `KButton(outlined: true)` (secondary), `KButton(color:)` for a semantic action, `KButton(haptic: false)` when the flow fires its own haptic. `KTextAction(haptic: false)` for plain navigation.
- **Size changes:** `KEaseSize` (never a bare `AnimatedSize`, which asserts at the zero duration reduced motion gives).
- **Animated data:** `KRing`, `KDabbaRings`, `KAnimatedCount`, `KRollingNumber`.
- **States:** `KShimmer*`, `KEmptyState`, `KErrorCard`, `KSuccessBanner`, `showKToast`.
- **Data pictures:** `KSparkline`, `KWhenSeen`, `BodyHub`, `MuscleCrop`, `FastDial`, `LiftTrend`, `KBadgeMedal`.
- **Small pieces:** `AmountStepper`, `KChip`, `KSectionTitle` (sentence case), `KSheetHeader`, `KDragHandle`, `showKSheet`, `KSegmented`.
- **Editorial:** `KHairline`, `KDotStat`, `KDotStats`, `KOptionRow`, `KTextAction`, `KAskKyno`, `KDot`, `KIcon`, `KynoMark`.
- **Brand:** `KShearWordmark`, `KShearText`, `KBrandIntro` (`lib/ui/k_brand_intro.dart`, `lib/ui/k_shear_text.dart`).

## Rules
1. No raw hex colours in screens. Use tokens (or the brand constants on always-dark surfaces).
2. Motion decorates state. The end state must be correct with animations off.
3. **Touch targets are at least 48dp.** The `IconButton` theme enforces 48x48 with a padded tap target (`main.dart`); custom targets size their hit area to 48dp even when the visual is slimmer (e.g. the weight card's 30 / 90 day switch). Icon-only targets have a semantic label.
4. Text scales with the user's setting: no `withClampedTextScaling`, no `textScaleFactor`, no `FittedBox` or ellipsis to make a real label fit. Check 1.0, 1.5 and 2.0.
5. Use `RepaintBoundary` around expensive or continuously animating painters.
6. Use `ValueNotifier` for ticking values, not `setState` on big trees.
7. Every screen must look intentional in **both** Graphite and Paper. Check both.

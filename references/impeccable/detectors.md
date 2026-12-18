# Detectors: the 62 rules, by eye

<!-- Adapted from crates/live/assets/antipatterns.json (v4.7.1) @ 3671d50f0ac9a662ce0615e85a256110c9cd720b (https://github.com/pbakaus/impeccable), Apache License 2.0, Copyright (c) Paul Bakaus. Rule ids, names and descriptions verbatim from the registry; the 'By eye' lines are ours. Adapted for Ricardo's pipeline 2026-10-25; see agent-creator/provenance/absorbed.json and provenance/LICENSE-impeccable-Apache-2.0.txt. -->

Upstream, these 62 rules run deterministically in a Rust detector over HTML, CSS and the rendered DOM. Here they're a checklist you (Naomi, or whoever runs `audit`, `critique` or `polish`) walk by eye over the source and, when a page is open, over the DOM, computed styles and console through the browser tools. Nothing runs; the rule text is the registry's own, the **By eye** line is how to spot it without the binary.

**How to report:** one line per hit, `rule-id · file:line (or selector) · what you saw`, grouped by file, counts by severity at the end. Say which rules you couldn't check and why (no running page, no browser tool, no DESIGN.md for the four design-system rules).

**Severity:** `error` blocks judgment of anything else (fix first); `warning` is a finding; `advisory` is a review prompt, never an automatic fix. Upstream waives an intentional hit with `data-impeccable-ignore="<rule-id>"` on the element; here, a line in the reply naming the rule and why it's intended does the same job. A pinned brief or the committed visual world overrides any rule below except the one ban (`kicker-above-heading`).

**Categories:** *slop* = tells of AI-generated UI (31 rules); *quality* = general craft defects (31 rules). Numbers 1-62 are ours, for citing; the id in backticks is upstream's and is what `/absorb --check-updates` matches on.

**Two caveats upstream states and we keep:** a clean pass is evidence, not proof of visual or accessibility quality; and the rules read web markup only (nothing here applies to native iOS/Android code).

## Slop: tells of AI-generated UI (31)

### 1. Side-tab accent border (`side-tab`) — warning

Thick colored border on one side of a card — the most recognizable tell of AI-generated UIs. Use a subtler accent or remove it entirely.

**By eye:** `border-left`/`border-right` of 2px or more in an accent colour on cards, alerts, callouts or list items.

### 2. Border accent on rounded element (`border-accent-on-rounded`) — warning

Thick accent border on a rounded card — the border clashes with the rounded corners. Remove the border or the border-radius.

**By eye:** The same thick side border on an element that also has `border-radius`; the corners show the clash.

### 3. Overused font (`overused-font`) — warning

Inter, Roboto, Fraunces, Geist, Plus Jakarta Sans, and Space Grotesk are used on so many sites they no longer feel distinctive. Each new wave of AI-generated UIs converges on the same handful of faces. Choose a face that gives your interface personality.

**By eye:** Read `font-family` and the loaded font files for Inter, Roboto, Fraunces, Geist, Plus Jakarta Sans, Space Grotesk.

### 4. Flat type hierarchy (`flat-type-hierarchy`) — warning

Dominant heading and body roles are separated by less than 1.25× at every step, leaving the size hierarchy flat. Add at least one stronger size step.

**By eye:** Compare the computed sizes h1 → h2 → body; if no adjacent step is 1.25× or more, it fires.

### 5. Gradient text (`gradient-text`) — warning

Gradient text is decorative rather than meaningful — a common AI tell, especially on headings and metrics. Use solid colors for text.

**By eye:** `background-clip: text` with a gradient, or `-webkit-text-fill-color: transparent` over a gradient background.

### 6. AI color palette (`ai-color-palette`) — warning

Purple/violet gradients and cyan-on-dark are the most recognizable tells of AI-generated UIs. A gradient in one of those hues is the tell on its own; flat neon ink on a dark ground is charged once a second tell hue joins it. Choose a distinctive, intentional palette.

**By eye:** Any purple/violet gradient; cyan or neon ink on a dark ground once a second tell hue joins it.

### 7. Cream / beige palette (`cream-palette`) — warning

A warm cream or beige page background has become the default "tasteful" AI surface, reached for by reflex. Choose a background that comes from a deliberate palette, not the safe warm off-white.

**By eye:** Page background in the warm off-white band (`#faf7f2`, `#fdfbf7`, `oklch(97% 0.01 80)` and neighbours) with no palette reason for it.

### 8. Nested cards (`nested-cards`) — warning

Cards inside cards create visual noise and excessive depth. Flatten the hierarchy — use spacing, typography, and dividers instead of nesting containers.

**By eye:** A bordered or shadowed box inside another bordered or shadowed box.

### 9. Monotonous spacing (`monotonous-spacing`) — warning

The same spacing value used everywhere — no rhythm, no variation. Use tight groupings for related items and generous separations between sections.

**By eye:** Read the computed margins and gaps: one value (16px, 24px) used inside groups and between sections alike.

### 10. Bounce or elastic easing (`bounce-easing`) — advisory

Bounce and elastic easing feel dated and tacky. Real objects decelerate smoothly — use exponential easing (ease-out-quart/quint/expo) instead.

**By eye:** `cubic-bezier` with a control point above 1 or below 0, `*-back`/`elastic`/`bounce` easings, spring keyframes.

### 11. Pulsing status dot (`pulsing-dot`) — warning

Small pulsing status dots simulate liveness decoratively. Reserve pulse animation for indicators tied to genuinely live, changing data; a static indicator with clear labeling is honest and calmer.

**By eye:** A small circle with a `pulse`/`ping` keyframe beside 'Live' or 'Online' text that never changes.

### 12. Decorative blinking cursor (`blinking-cursor`) — advisory

A blinking text cursor animated into a hero or landing section simulates typing where no input exists. It borrows the dev-tool aesthetic as decoration. Real editable fields draw their own caret; anywhere else, let the composition hold attention without a fake prompt.

**By eye:** A `|` or block with a blink keyframe in a hero, no input next to it.

### 13. Shape-assembled illustration (`shape-assembled-illustration`) — advisory

A large inline SVG that builds a pictorial scene from a pile of primitive shapes reads as placeholder clip art, not illustration. Icons, logos, and data graphics are fine at their scale; a hero-sized visual deserves real artwork, a photograph, or a deliberately drawn graphic.

**By eye:** A hero-sized inline `<svg>` built from dozens of `<rect>`, `<circle>` and `<path>` primitives.

### 14. Glowing shadow accents (`dark-glow`) — warning

Colored glow shadows — a zero-offset chromatic halo (box- or text-shadow) on any background, or any colored blurred shadow on a dark background — are the default "cool" look of AI-generated UIs. Use neutral elevation shadows and subtle, purposeful lighting instead.

**By eye:** `box-shadow: 0 0 Npx <colour>` (zero offset, chromatic), or any coloured blurred shadow on a dark page.

### 15. Radial-gradient background halo (`radial-halo`) — warning

A chromatic radial-gradient wash — saturated at the center, fading to transparent — used as a decorative background glow on a dark page. Same tell as glowing shadows, drawn with a gradient instead of a shadow. Ground the surface with a solid or subtly shifted background instead.

**By eye:** `radial-gradient(<saturated colour>, transparent)` as a background wash on a dark page.

### 16. Decorative radial spotlight glow (`radial-spotlight-glow`) — warning

An accent-colored radial gradient fading to transparent, dropped behind a hero or section as a "spotlight" and bright enough against that surface to read as a cloud floating over the copy. It is a reflex AI decoration — the translucent cousin of the saturated radial halo. Let the surface stand on its own, or light the composition with a deliberate material accent rather than a floating colored haze.

**By eye:** A translucent accent `radial-gradient` positioned behind a hero or section heading, bright enough to read as a cloud.

### 17. Auto-scrolling marquee (`marquee`) — warning

Continuously auto-scrolling content demands attention it has not earned and hides half its content at any moment. Reserve motion for content that changes; let readers move at their own pace.

**By eye:** `<marquee>`, or a looping `translateX` keyframe moving a strip of logos or quotes.

### 18. Icon tile stacked above heading (`icon-tile-stack`) — warning

A small rounded-square icon container above a heading is the universal AI feature-card template — every generator outputs this exact shape. Try a side-by-side icon and heading, or let the icon sit in flow without its own container.

**By eye:** Feature cards: small rounded square with an icon, then heading, then text, stacked vertically.

### 19. Italic serif display headline (`italic-serif-display`) — warning

Oversized italic serif (Fraunces, Recoleta, Playfair, Newsreader-italic) as the primary hero headline reads as taste in isolation but has become the universal AI-startup landing page hero. Set roman, or move to a non-serif display face. Editorial / magazine register may legitimately want this — judge by context.

**By eye:** The hero h1 set in an italic serif (Fraunces, Recoleta, Playfair, Newsreader).

### 20. Hero eyebrow / pill chip (`hero-eyebrow-chip`) — warning

A tiny uppercase letter-spaced label sitting immediately above an oversized hero headline — or the same shape rendered as a pill chip — is now the default AI SaaS hero. Drop the eyebrow, integrate the kicker into the headline, or run it as a navigation breadcrumb instead.

**By eye:** A tiny uppercase tracked label or pill directly above the hero h1.

### 21. Kicker / eyebrow label above heading (`kicker-above-heading`) — warning

A tiny tracked uppercase or small-caps label sitting as its own block directly above a heading is banned outright, repeated or not. Generated kickers never earn their place: the heading carries its own weight. Delete the label and let the heading speak; if the words matter, work them into the heading or the body.

**By eye:** Any tiny uppercase or small-caps label as its own block right above a heading. A ban, not a default.

### 22. Tiny numbered section labels (`numbered-section-labels`) — advisory

Small numeric index labels riding next to section headings, repeated section after section, are AI editorial scaffolding — a page numbering its own chapters instead of earning structure. Let hierarchy, content, and rhythm carry the sequence.

**By eye:** `01`, `02`, `03` riding beside section headings down the page.

### 23. Em-dash overuse (`em-dash-overuse`) — advisory

Em-dash saturation in body copy is an AI cadence tell. Advisory only: humans use em-dashes legitimately, so this fires only on saturation — at least 8 em-dashes (— or --) at a density near one per 500 characters of body text — never on a long article that uses a few. Prefer commas, colons, periods, or parentheses.

**By eye:** Count em-dashes in body copy: 8 or more at about one per 500 characters.

### 24. Marketing buzzword (`marketing-buzzword`) — warning

Generic SaaS phrases (streamline / empower / supercharge / world-class / enterprise-grade / next-generation / cutting-edge / etc) are instant AI tells. Pick a specific verb and noun that says what the product literally does.

**By eye:** Grep the copy for streamline, empower, supercharge, world-class, enterprise-grade, next-generation, cutting-edge, seamless.

### 25. Aphoristic-cadence copy (`aphoristic-cadence`) — warning

Three or more sections landing on a short rebuttal sentence ("X. No Y." / "X. Just Y.") or a manufactured-contrast aphorism ("Not a feature. A platform.") reads as AI cadence, not voice. Once is fine; the pattern is the tell.

**By eye:** Three or more sections ending on 'X. No Y.' / 'X. Just Y.' / 'Not a feature. A platform.'

### 26. Oversized hero headline (`oversized-h1`) — warning

A full-sentence headline set at display size ends up dominating the viewport, leaving no room for anything else above the fold. A punchy one- or two-word headline at that size is fine — the problem is a long headline blown up too large. Set long headlines smaller, or tighten the copy.

**By eye:** A full-sentence h1 at display size that fills the first viewport on its own.

### 27. Crushed letter spacing (`extreme-negative-tracking`) — warning

Letter-spacing pulled tighter than the point where characters keep their own shapes costs legibility. Tighten display type optically, not destructively.

**By eye:** `letter-spacing` tighter than about -0.04em on display type; glyphs touching or overlapping.

### 28. Hairline border with wide shadow (`gpt-thin-border-wide-shadow`) — advisory

Every card of this row wears a hairline border paired with a wide, diffuse shadow, which is a recurring generated-UI signature. One floating panel earns both; a whole row wearing them reads as a default nobody chose. Across the row, commit to one: a defined edge or a soft elevation.

**By eye:** Every card in a row has a 1px border AND a wide soft shadow.

### 29. Repeating-gradient stripes (`repeating-stripes-gradient`) — advisory

Repeating-gradient stripes used as surface decoration are a recurring generated-UI signature. Reach for a deliberate texture or leave the surface plain.

**By eye:** `repeating-linear-gradient` stripes used as surface decoration.

### 30. Decorative grid-line background (`codex-grid-background`) — advisory

A decorative grid or line-field background drawn with hairline linear-gradient layers tiled by a fixed pixel cell is a recurring generated-UI signature. Reserve grid overlays for actual canvas, map, blueprint, or measurement surfaces; elsewhere use product structure or a plain surface.

**By eye:** Hairline `linear-gradient` layers tiled by a fixed `background-size` (grid paper) behind ordinary content.

### 31. Theater framing copy (`theater-slop-phrase`) — advisory

Dismissing something as "theater" is a recurring generated-copy tic. Say plainly what the thing does or does not do.

**By eye:** The copy dismisses something as 'theater' ('security theater', 'no theater').

## Quality: craft defects (31)

### 32. Organic contour drawn as clip-path (`organic-clip-path`) — warning

A clip-path polygon with many arbitrary vertices, or a curved clip-path path(), is CSS approximating a torn edge, blob, or silhouette. It reads as the cheap version of the effect and is usually a produced or photographic material replaced with code. Derive an alpha matte from the real image, or ship the shape as a cut-out raster; keep clip-path for geometry (cut corners, diagonals, hexagons).

**By eye:** `clip-path: polygon(...)` with many vertices, or `clip-path: path(...)`, approximating a blob, torn edge or silhouette.

### 33. Raster buried under a wash or opacity (`buried-raster`) — warning

A background image under a near-opaque gradient wash, or a raster on an element at near-zero opacity, never reaches the screen: the page shows the wash, and the produced texture or photo ships as a compliance token. Let the material show (a tint under 0.9 alpha, a blend mode, an opacity you can see) or remove the file.

**By eye:** A `background-image` under a gradient at 0.9 alpha or more, or an `<img>` at near-zero opacity.

### 34. Hard offset shadow (`hard-offset-shadow`) — advisory

A visible, unblurred shadow displaced by at least 4px can belong to an intentional neobrutalist direction. Check whether it fits the intended design; this is a review prompt, not evidence of AI authorship or a request to remove it automatically. Waive intentional uses with data-impeccable-ignore="hard-offset-shadow".

**By eye:** `box-shadow: 4px 4px 0 ...` (offset, zero blur). Advisory: ask whether the world is actually neobrutalist.

### 35. Broken or placeholder image (`broken-image`) — warning

<img> tags with empty src, missing src, or placeholder values ship as broken-image boxes. Use real images, generated assets, or remove the tag.

**By eye:** `<img>` with a missing or empty `src`, or a placeholder URL; a broken-image icon in the render.

### 36. Uncaught script error on load (`script-error`) — error

A script threw an uncaught exception or failed to parse while the page loaded. Broken JavaScript silently kills reveals, interactions, and dynamic content, and can leave most of a page invisible. Fix the error before judging anything else.

**By eye:** The console shows an uncaught exception or parse error on load. Fix it before judging anything else.

### 37. Content invisible at rest (`content-hidden-at-rest`) — error

A large share of the page text sits at opacity 0 or visibility hidden even after every reveal handler had a chance to run. This is the failed-reveal signature: the content shipped but never becomes visible. Make content visible by default and let JavaScript enhance its entrance instead of gating its existence.

**By eye:** Large text blocks still at `opacity: 0` or `visibility: hidden` after load (a failed reveal). Disable JS and look.

### 38. Cards flush against the scroller edge (`edge-flush-cards`) — warning

Cards inside a horizontal scroller or tab panel sit flush against the container edge at rest while keeping a gutter on the other side, so their edges and rounded corners get cut off. Usually the panel is sized wider than its clip box. Keep a consistent inset on both sides.

**By eye:** Cards in a horizontal scroller or tab panel touching one container edge while the other side keeps a gutter.

### 39. Text occluded by an overlapping element (`text-occlusion`) — warning

Text is painted under an opaque element or a second text run, so part of it cannot be read. A decorative box, a stacked layer, or an inline element with leaked padding lands on the words instead of beside them. Give overlapping layers room, or move the text out from under the layer above it.

**By eye:** Text painted under an opaque box or a second text run; read every overlapped region, don't assume.

### 40. One column stretches the first viewport (`first-viewport-column-overflow`) — warning

A multi-column opening section lets one column run far past the fold while its sibling fits in a single viewport, so the short column floats in dead space and the fold falls deep inside one section. Balance the columns, cap the tall one, or let the long content flow below the opening row.

**By eye:** A two-column opening section where one column runs far past the fold and the other stops in the first viewport.

### 41. Gray text on colored background (`gray-on-color`) — warning

Gray text looks washed out on colored backgrounds. Use a darker shade of the background color instead, or white/near-white for contrast.

**By eye:** Grey text (`#888`, `text-gray-500`) on a coloured surface.

### 42. Low contrast text (`low-contrast`) — warning

Text does not meet WCAG AA contrast requirements (4.5:1 for body, 3:1 for large text). Increase the contrast between text and background.

**By eye:** Measure the computed text/background pairs: under 4.5:1 for body, under 3:1 for large text, fails WCAG AA.

### 43. Line length too long (`line-length`) — warning

Text lines wider than ~80 characters are hard to read. The eye loses its place tracking back to the start of the next line, so it is measured on the lines that rendered and charged when more than one of them runs long. Add a max-width (65ch to 75ch) to text containers.

**By eye:** Prose lines longer than about 80 characters; no `max-width` in `ch` on the text container.

### 44. Cramped padding (`cramped-padding`) — warning

Text is too close to the edge of its container. Two shapes: (1) an element with its own text where the space between the rendered text and the border box is too small for the font size, and (2) a wrapper whose children's text lands flush against a visible boundary (border, outline, or non-transparent background) with nothing to inset it. Add at least 8px (ideally 12–16px) of space inside bordered, outlined, or colored containers.

**By eye:** Text closer than 8px to a visible border, outline or background edge.

### 45. Body text touching viewport edge (`body-text-viewport-edge`) — warning

Body paragraphs render flush against the left or right viewport edge with no container providing horizontal padding: closer than 16px, or 12px on viewports 480px wide or narrower. Wrap content in a container with at least 16px (ideally 24-32px) of horizontal padding, or apply max-width with mx-auto. Body text that runs past the viewport edge is reported once per page as overflow, naming the widest element: constrain that element's width instead of adding padding.

**By eye:** Paragraphs closer than 16px (12px at 480px wide or narrower) to the viewport edge.

### 46. Tight line height (`tight-leading`) — warning

Line height below 1.3x the font size makes multi-line text hard to read. Use 1.5 to 1.7 for body text so lines have room to breathe.

**By eye:** `line-height` below 1.3 on multi-line text.

### 47. Skipped heading level (`skipped-heading`) — warning

Heading levels should not skip (e.g. h1 then h3 with no h2). Screen readers use heading hierarchy for navigation. Skipping levels breaks the document outline.

**By eye:** An h3 with no h2 before it, and so on. Read the document outline.

### 48. Heading crowded against the previous block (`heading-rhythm`) — warning

A heading binds to the content it introduces, so the rendered space above it should exceed the space below it. When headings across a page sit as close or closer to the block above than to their own content, every section reads as if it captions the previous one. Open up the space above each heading.

**By eye:** The space above a heading is equal to or smaller than the space below it, so headings read as captions of the previous block.

### 49. Justified text (`justified-text`) — warning

In a column this narrow, justifying without hyphenation stretches the word spaces until vertical rivers of white run down the block. Use text-align: left, widen the measure, or enable hyphens: auto if you must justify. Scripts that justify on a character grid or by elongating glyphs, such as CJK, Thai and Arabic, are not affected and are not reported.

**By eye:** `text-align: justify` in a narrow column without `hyphens: auto`; rivers of white run down the block.

### 50. Straggler (`straggler`) — advisory

The last line of this paragraph holds one word, which leaves a hole under the block. Set text-wrap: pretty on body copy (Chrome, Safari) to pull a word down beside it. Where a browser ignores it, edit the last sentence or bind the last two words with a no-break space. Keep it if the break is intended.

**By eye:** A paragraph whose last line is a single word. Advisory.

### 51. Unbalanced heading (`unbalanced-heading`) — advisory

This heading wraps with its last line far shorter than the line above, often one word alone. Set text-wrap: balance on headings so the lines come out near even, or rewrite it to fit. Keep it if the break carries weight on purpose.

**By eye:** A wrapped heading whose last line is far shorter than the one above, with no `text-wrap: balance`. Advisory.

### 52. Tiny body text (`tiny-text`) — warning

Body text below 12px is hard to read, especially on high-DPI screens. Use at least 14px for body content, 16px is ideal.

**By eye:** Body text under 12px.

### 53. Undersized functional text (`undersized-ui-text`) — warning

Interactive and content-bearing UI text (links, buttons, nav items, labels, table cells, meta rows, timecodes) below 11px is a legibility failure, not a style choice. WCAG sets no absolute pixel floor, but functional text under 11px is a defensible quality bar: it fails on high-DPI and small viewports and it degrades tap and read targets. The 11px floor holds even inside a footer; only non-interactive legal smallprint gets the softer 10px floor. Being ON the DESIGN.md size ramp does not exempt a value here: adding 8px to the ramp launders the token but not the legibility problem, and that is exactly the escape hatch this rule closes. Exempts sup/sub, visually-hidden (sr-only) text, and code/terminal contexts. Decorative letterspaced micro-labels are still functional and stay in scope.

**By eye:** Links, buttons, nav items, labels, table cells, meta rows under 11px (10px only for non-interactive legal smallprint).

### 54. All-caps body text (`all-caps-body`) — warning

Long passages in uppercase are hard to read. We recognize words by shape (ascenders and descenders), which all-caps removes. Reserve uppercase for short labels and headings. Only a run that reads as a sentence counts: 80 characters or more of an element's own text. Buttons, nav items, kickers and eyebrows set in caps are a convention and stay silent.

**By eye:** 80 characters or more of running text under `text-transform: uppercase`.

### 55. Wide letter spacing on body text (`wide-tracking`) — warning

Letter spacing above 0.05em on body text disrupts natural character groupings and slows reading. Reserve wide tracking for short uppercase labels only.

**By eye:** `letter-spacing` above 0.05em on body text.

### 56. Content overflowing its container (`text-overflow`) — warning

Content renders wider than its container and the spill does harm: a clipping ancestor cuts it off, it runs into another box, or it reaches the viewport edge. Let text wrap, constrain widths, or give the region a deliberate scroll affordance.

**By eye:** Content wider than its box that gets clipped, overlaps a neighbour or reaches the viewport edge. Resize to 320px and look.

### 57. Same text repeated inside one container (`repeated-container-text`) — warning

The same literal text rendered three or more times in structurally different spots inside a single card or panel is redundant messaging — usually a status or label wired into every slot of a template. Say it once, in the slot where it matters most.

**By eye:** The same literal string three or more times inside one card or panel.

### 58. Positioned child clipped by overflow container (`clipped-overflow-container`) — advisory

A clipping container (overflow hidden or clip) wrapping an absolutely-positioned child cuts off tooltips, menus, and popovers that need to escape. Let the overflow be visible, or move the positioned layer out of the clip.

**By eye:** `overflow: hidden` or `clip` on an ancestor of a tooltip, menu or popover. Advisory.

### 59. Font outside DESIGN.md (`design-system-font`) — warning

A font is used that is not declared in DESIGN.md typography. Use the documented type system or update DESIGN.md if this is an intentional brand addition.

**By eye:** A `font-family` not declared in DESIGN.md typography.

### 60. Color outside DESIGN.md (`design-system-color`) — advisory

A literal color is outside the DESIGN.md palette and sidecar tonal ramps. This may be legitimate, but it should be an intentional design-system addition rather than drift.

**By eye:** A literal colour outside DESIGN.md's palette and ramps. Advisory.

### 61. Radius outside DESIGN.md (`design-system-radius`) — advisory

A border-radius value is outside the DESIGN.md rounded scale. Use a documented radius token or update the design system if the new shape is intentional.

**By eye:** A `border-radius` off DESIGN.md's rounded scale. Advisory.

### 62. Font size outside DESIGN.md (`design-system-font-size`) — advisory

A literal font-size is off the type ramp documented in DESIGN.md typography. Use a documented size step or update the design system if the new step is intentional.

**By eye:** A `font-size` off DESIGN.md's type ramp. Advisory.

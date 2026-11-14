# Murmur website: responsive behaviour

Applies to all four directions: A · Voiceprint, B · Subject Covers, C · Question Paper and D · Pastel Cards. Where a direction differs, it is named. Widths are CSS pixels. The Paper page "Website" draws B and D at 768, 1024 and 1920, and D at 320. Where an artboard and this document disagree, this document wins. Every other width follows this document.

## 1. Breakpoints

Mobile-first: the base styles are the 320 layout, and each `min-width` query adds to it.

| Name | Range | Columns | Side margin | Gutter | Content width |
|---|---|---|---|---|---|
| `xs` small phone | 320–389 | 4 | 16 | 12 | fluid |
| `sm` phone | 390–767 | 4 | 16 | 12 | fluid |
| `md` tablet portrait | 768–1023 | 8 | 32 | 16 | fluid |
| `lg` tablet landscape, small laptop | 1024–1279 | 12 | 40 | 20 | fluid |
| `xl` laptop | 1280–1439 | 12 | 56 | 24 | fluid |
| `2xl` desktop | 1440–1919 | 12 | 64 | 24 | 1312 |
| `3xl` wide | 1920+ | 12 | auto | 24 | 1312, centred |

```css
:root {
  --margin: 16px;
  --gutter: 12px;
  --content-max: 1312px; /* 1440 − 2 × 64 */
}
@media (min-width: 768px)  { :root { --margin: 32px; --gutter: 16px; } }
@media (min-width: 1024px) { :root { --margin: 40px; --gutter: 20px; } }
@media (min-width: 1280px) { :root { --margin: 56px; --gutter: 24px; } }
@media (min-width: 1440px) { :root { --margin: 64px; } }

.container {
  width: min(100% - 2 * var(--margin), var(--content-max));
  margin-inline: auto;
}
```

**Content never stretches past 1312.** Section backgrounds still run edge to edge: A's spectrogram band, B's cover colour, C's rules and D's peach and charcoal fields are all full-bleed. Only the content inside sits in `.container`. Reading measures are capped separately: body copy at 68ch, lead paragraphs at 40ch.

Queries use `min-width` in px, never device names. Pointer-dependent rules use `(pointer: coarse)`, never width alone.

## 2. Fluid type

Each step is `clamp(min, preferred, max)` with rem bounds. The preferred value always mixes rem and vw, so browser zoom keeps working. **Rule: max ÷ min ≤ 2.5 on every step.** This keeps text resizable to 200% (WCAG 1.4.4) even though vw does not grow with zoom.

### Shared scale

| Token | Use | clamp() | 320 | 768 | 1440 |
|---|---|---|---|---|---|
| `--step-display` | Hero headline (D) | `clamp(2.5rem, 1.75rem + 3.75vw, 5.25rem)` | 40 | 57 | 82 → 84 cap at ~1490 |
| `--step-h2` | Section headings | `clamp(2rem, 1.35rem + 3.2vw, 4rem)` | 32 | 46 | 64 |
| `--step-h3` | Step, card and panel headings | `clamp(1.25rem, 1rem + 1.1vw, 1.75rem)` | 20 | 24 | 28 |
| `--step-h4` | Note section headings | `clamp(1.0625rem, 0.98rem + 0.4vw, 1.375rem)` | 17 | 19 | 22 |
| `--step-lead` | Hero description | `clamp(1.0625rem, 0.95rem + 0.45vw, 1.3125rem)` | 17 | 19 | 21 |
| `--step-body` | Body copy | `clamp(1rem, 0.96rem + 0.18vw, 1.125rem)` | 16 | 17 | 18 |
| `--step-small` | Secondary copy, nav links | `clamp(0.875rem, 0.85rem + 0.1vw, 0.9375rem)` | 14 | 15 | 15 |
| `--step-caption` | Dates, sample labels, placeholders | `0.8125rem` fixed | 13 | 13 | 13 |

Line heights: display 1.02, h2 1.06, h3 1.2, body 1.55, small 1.45, caption 1.4. Tracking: display −0.035em, h2 −0.03em, h3 −0.01em, body 0, uppercase labels +0.08em or more. Nothing goes below 13px except A's monospaced timestamps, which bottom out at 12px.

### Direction overrides

| Direction | Display | Notes |
|---|---|---|
| A · Voiceprint | `clamp(3.25rem, 1.5rem + 7.2vw, 8rem)`, i.e. 52 → 128. Anybody at width 58 throughout | Section heads use `--step-h2` in Anybody at width 58, uppercase. Mono timestamps are `clamp(0.75rem, 0.72rem + 0.1vw, 0.8125rem)` |
| B · Subject Covers | `clamp(2.5rem, 1.9rem + 3.6vw, 4.75rem)`, i.e. 40 → 76. Archivo at width 125 | The expanded width runs wide: below 390, step down to width 112 so "Maths notes that" fits on two lines |
| C · Question Paper | `clamp(2.5rem, 1.9rem + 3.6vw, 4.75rem)` | Answer text (Source Serif 4) uses `--step-body` at line-height 36/32 so it sits on the answer rules. The rule pitch steps 32 → 36 at `md` |
| D · Pastel Cards | `--step-display` | Card titles inside mockups are part of the screenshot and do not follow the scale |

## 3. Spacing

| Token | clamp() | 320 | 1440 |
|---|---|---|---|
| `--space-3xs` | `0.25rem` | 4 | 4 |
| `--space-2xs` | `0.5rem` | 8 | 8 |
| `--space-xs` | `0.75rem` | 12 | 12 |
| `--space-s` | `clamp(0.875rem, 0.8rem + 0.3vw, 1rem)` | 14 | 16 |
| `--space-m` | `clamp(1.25rem, 1.1rem + 0.6vw, 1.5rem)` | 20 | 24 |
| `--space-l` | `clamp(1.75rem, 1.4rem + 1.4vw, 3rem)` | 28 | 48 |
| `--space-xl` | `clamp(2.5rem, 1.8rem + 2.8vw, 4.5rem)` | 40 | 72 |
| `--space-section` | `clamp(4rem, 2.5rem + 6vw, 7.5rem)` | 64 | 120 |

Use `--space-section` for section padding top and bottom, `--space-l` between a section heading and its content, `--space-m` between sibling blocks, and `--space-xs` for D's card gaps and B's tab gaps.

## 4. Section by section

### Navigation

| Width | All directions |
|---|---|
| ≥1024 | Wordmark, then How it works · Privacy · Download, then the primary button (A: Download for Mac, cobalt; B: nav set on the cover, no button, because the label panel holds the actions; C: black button; D: charcoal rounded rectangle) |
| 768–1023 | Wordmark, the primary button, and a menu button. The three links move into the menu |
| <768 | Wordmark and a menu button. A, B and C also show a "Download" text link before the menu. D shows only the menu square (52 × 52, radius 14) |

**The menu** is a full-height sheet in the direction's own world: A white with graphite rules, B the cover colour, C white with the paper's black rules, D charcoal. Links sit in 56-tall rows, with the primary download action last and full width. The sheet traps focus while open; Escape and the close button dismiss it, and focus returns to the menu button. The menu button has `aria-expanded` and `aria-controls`. The nav is not sticky below 768; at 768 and above it may stick after the hero has scrolled past.

### Hero

Stacking order below 1024, in every direction: **headline → description → privacy line → actions → requirements and placeholder line → visual**. The visual always comes after the actions, so the primary action is in the first viewport at 390 × 844. On touch widths (<1024), "Get it on iPhone" is the first action; from 1024 up, "Download for Mac" is first.

**A · Voiceprint.** At ≥1024, the headline and the copy column sit side by side, and the spectrogram band is full-bleed below at 320 tall, with bookmark labels showing the timestamp and outline text. At 768–1023, the band is 260 tall; labels show the timestamp only, with the outline text in a list under the band. Below 768, the band is 180–240 tall and uses the mobile asset, with timestamps only. The four bookmarks keep their true proportional positions at every width (left = t ÷ 52 min). They never reflow into a list inside the band.

**B · Subject Covers.** At ≥1024, the label panel sits left, up to 940 wide, and the six vertical subject tabs hang off the right edge. At 1920, the label panel stays in the 1312 container. The tab rail anchors to the container's right edge and its tab colours bleed to the viewport edge, because the tabs belong to the book's edge, not the content. At 768–1023, the label panel goes full container width and the tabs become a horizontal row of six under the panel, wrapping to two rows of three at 768. Below 768, the label panel is full width; the tabs become a wrapping row of small tabs, 44 tall. They never scroll sideways, which supersedes the clipped rail drawn on the 390 artboard. "The audio never leaves your device" and the requirements print at the cover's foot at every width.

**C · Question Paper.** At ≥1024, the title column and the instructions column sit side by side, 60/40. At 768–1023, they stack: title, description, instructions box, information box, actions. Below 768, the information box is dropped from the hero, and its two facts appear in Q2 instead. "Turn over" stays bottom right at every width.

**D · Pastel Cards.** At ≥1280, the copy column sits left (≤600). Two phones tilted 14° sit on the right half, and the reading-view phone is allowed to crop at the container edge plus the margin. At 1920, both phones stay inside the 1312 container: they crop at the container edge, not the viewport edge, and the peach runs full-bleed. At 1024–1279, the same layout applies with the phones scaled to 0.85, and the second phone crops harder. At 768–1023, the copy column stacks on top at full width (max 640), then a 560-tall phone stage shows the library phone at −12° plus the reading-view phone peeking from the right. Below 768, the copy stacks on top and a single library phone at −12° crops off the right edge, in a 520-tall stage. At 320–389, the phone is at −8°, 280 wide, with the reading phone omitted. These are art-directed sources (§5), not one image scaled.

### How it works

| Width | A | B | C | D |
|---|---|---|---|---|
| ≥1024 | Three columns with vertical dividers | Ruled page; the margin numbers sit in the margin at x = margin + 120; one column of steps at max 820 | Question with parts (a)–(c); marks column on the right | Three columns: state mockup on top, text below |
| 768–1023 | Steps stacked, each full width with a top rule | Same; the margin line moves to 72 and the numbers to 24–56 | Same; the marks stay right-aligned | Each step is a row: mockup left (8 of 8 columns → 4), text right (4 of 8) |
| <768 | Stacked | Margin line at 44; numbers 22px in the margin | Stacked; marks stay inline with the question line, never wrapping (`white-space: nowrap`) | Stacked: the recording-state mockup once, then three text steps |

D's three state mockups (recording, transcribing, notes ready) are part of the content, not decoration. Below 768 only the recording state shows; the other two states are described in text.

### Folder colours (B and D)

In D, a lecture card's colour is its folder's stored tint, from the canonical mapping in docs/design/redesign-2026-11/desktop/brief.md: slate → cyan #94DCE8, moss → lime #E7EB9F, clay → salmon #F2AB93, tan → peach #F6CD8F, sage → teal #8FCDBF, rose → pink #E895B0, unfiled → lilac #C893D6. The site never says that colour comes from the subject; the subject sets the note's shape. B's cover colours are B's own marketing palette and are not tints.

### Card grids

There are two grids. D's subject masonry has seven subject cards plus the meetings card; B's "other subjects" legend has six items.

| Width | D subject masonry | B legend | D in-phone cards |
|---|---|---|---|
| 320–389 | 1 column | 1 column | Screenshot (fixed) |
| 390–767 | 2 columns, masonry | 2 columns | Screenshot |
| 768–1023 | 3 columns, masonry | 3 columns | Screenshot |
| 1024–1279 | 4 columns | 3 columns | Screenshot |
| ≥1280 | 4 columns, Maths card tall | 6 columns | Screenshot |

Masonry is CSS columns (`columns: N; column-gap: 12px`) with `break-inside: avoid`. Do not use JS layout. Reading order is the DOM order: Maths, Science, History, English, Economics, Computer science, No subject, Meetings. This is the same at every width, so a screen reader hears the same sequence. Cards keep radius 12 and gap 12 at every width.

### Sample note

- **A.** At ≥1024, the note sheet has two columns: outline, results and "set" on the left (420), worked example, watch out and exam question on the right. Below 1024 it is one column: the right column stacks above the left (`flex-direction: column-reverse`), giving worked example, watch out, exam question, then outline, results, set. The worked example comes first because it is the claim. The subject switcher becomes a wrapping row of 44-tall chips below 768.
- **B.** At ≥1024, the divider tabs sit above a two-column ruled note. At 768–1023, it is one column on the ruled page, with the right column stacked above the left: worked example, exam question, set, then results, watch out, outline. The divider tabs wrap to two rows. Below 768, it is one column, the margin at 30, and the other-subjects tabs reduced to colour stubs. The text stays on the 32 pitch.
- **C.** At ≥1024, the answer box sits left with the examiner's green-pen margin column on the right, each comment aligned to its section's rule. Below 1024, each green comment moves inline under its section, prefixed by the tick, still in Caveat but at 22px. The subject table becomes a definition list (subject on one line, sections below) under 768.
- **D.** The note appears inside the reading-view phone (hero) and the Mac window (pairing section). Both are screenshots. The note's text content also appears as real text in the pairing section's caption below 768, so it is never only inside an image.

### Mac and iPhone pairing (D)

At ≥1024, the heading sits top left with the meeting-offer HUD top right; the Mac window is tilted −3° below them, and a phone overlaps it bottom right. At 768–1023, the heading sits full width, the HUD goes under it untilted at full width, and the Mac window sits below with the phone omitted. Below 768, the Mac window is dropped. The HUD is shown untilted at full width, because the offer is the behaviour that matters and a Mac window at 358 wide is unreadable.

### Privacy

- **A.** At ≥1024, the signal path is horizontal: device stages, the cobalt boundary, server stages. Below 1024 it turns vertical: device stages on top, the boundary as a horizontal cobalt rule labelled "Text only crosses", server stages below. The four instruments go 4 columns at ≥1024, 2 × 2 at 768–1023, and 1 column below 768.
- **B.** The back-cover printed table has two columns (What / Where it goes) at ≥768. Below 768, each row stacks: the "what" in bold, the "where" beneath.
- **C.** The mark-scheme table has three columns at ≥768. Below 768, each row becomes a bordered block: the answer, then "Mark: 1", then the guidance. "Do not accept: nothing leaves the device" stays bold and visible at every width.
- **D.** The two big cards (Stays / Leaves) sit side by side at ≥768 and stack below. The two small cards (Needs no network / No account) sit side by side at ≥1024 and stack below.

The pairing of "what stays" and "what leaves" must be adjacent at every width. Never separate them across a fold with other content between.

### Download

Two platform panels side by side at ≥768, stacked below. On touch widths (<1024), the iPhone panel comes first. Each panel's button is full width below 768. The placeholder line sits under the panels at every width.

### Footer

At ≥1024, one row: brand and publisher line left, links right. At 768–1023, two rows: brand, then links wrapping with 24px gaps. Below 768, stacked: brand, then links wrapping with 20 × 8 gaps, then the publisher line. Every link is 44 tall on touch widths.

## 5. Images and art direction

1. **Mockups are images, not live HTML.** D's phones, the Mac window and the HUD, A's spectrograms, and B's tabs and covers are a mix of CSS and assets:
   - **D:** each composition is exported per breakpoint group: `hero-wide` (≥1280, two phones), `hero-md` (768–1279, two phones, tighter crop), `hero-sm` (390–767, one phone) and `hero-xs` (<390, one phone at −8°). These are delivered with `<picture>` and `media` sources. They are not one image scaled down.
   - **A:** the spectrogram is an SVG with `preserveAspectRatio="none"` for the full-bleed band; a separate mobile SVG has fewer, wider columns. Bookmarks are HTML positioned over it in percentages.
   - **B:** the covers, tabs and ruled pages are pure CSS. The ruled lines use `repeating-linear-gradient` at the pitch in §2.
2. **Formats.** Raster mockups ship as AVIF with a WebP fallback, at 1×, 2× and 3× via `srcset`, with `sizes` matching the container width: `(min-width: 1440px) 656px, (min-width: 1024px) 50vw, 100vw`.
3. **Aspect ratio.** Every image box declares `aspect-ratio`, or `width` and `height` attributes, so nothing shifts on load. Phone stages are fixed-ratio boxes (hero-wide 3:2, hero-md 4:3, hero-sm 3:4, hero-xs 3:4) with `overflow: hidden` and `object-fit: cover` anchored by `object-position` so the cards stay in frame.
4. **Alt text.** A screenshot whose content matters gets a short alt describing what it shows, e.g. "Murmur on iPhone: lecture cards coloured by subject." Purely decorative strips (A's footer spectrogram, B's colour stubs) get `alt=""`. The "Sample screens" label is HTML text next to the image, never baked into it.
5. **Loading.** The hero image is `loading="eager"` with `fetchpriority="high"`; everything below the fold is `loading="lazy"`.
6. **Fonts.** Self-hosted WOFF2, `font-display: swap`, with a size-adjusted fallback so headings do not jump.

## 6. Accessibility at every width

- **Reflow (WCAG 1.4.10).** At 320 CSS px there is no horizontal page scroll. Nothing has a fixed width above 100%. B's subject tab rail and every chip row wrap below 768 instead of scrolling. Tilted phones sit inside `overflow: hidden` stages so their rotation never widens the page. Long words such as "Accessibility and Input Monitoring" wrap; `overflow-wrap: anywhere` is set on headings.
- **Text resize (WCAG 1.4.4).** Sizes are in rem. The clamp rule in §2 (max ÷ min ≤ 2.5, a rem term in every preferred value) is mandatory. Containers that hold text never have fixed heights; D's card heights are `min-height` only. Test at 200% zoom at 1280 and 1440: nothing is clipped, nothing overlaps, and every action stays reachable.
- **Text spacing (WCAG 1.4.12).** Layouts survive line-height 1.5, paragraph spacing 2×, letter spacing 0.12em and word spacing 0.16em. B's and C's ruled lines are decorative, and text may come off the rules under these overrides.
- **Targets.** Every control is at least 44 × 44 on touch widths and under `(pointer: coarse)`, with 8px between adjacent targets. D's 52-square controls exceed this. A's and C's inline links in the footer and the placeholder lines get 44-tall hit areas through padding.
- **Orientation.** Nothing is locked; the 1024 layout serves tablet landscape.
- **Reduced motion.** Under `prefers-reduced-motion: reduce`: no parallax on D's tilted mockups, no scroll-linked transforms, no animated spectrogram sweep in A. Section reveals become instant, and the menu sheet crossfades instead of sliding. The tilts themselves are static, so they stay.
- **Focus.** Visible focus at every width, in each direction's own ink: A cobalt 3px with a 2px offset; B 3px white on the cover and #121212 on the pages; C 3px black; D 3px #1C1C1C on peach and #FFFFFF on charcoal.
- **Contrast** holds at every width, because colour pairs don't change with layout. The pairs and ratios are in brief-murmur-website.md.

## 7. Breakpoint checklist for the build

At 320, 390, 768, 1024, 1280, 1440 and 1920, and at 200% zoom on 1440, check that:

1. there is no horizontal scroll;
2. the primary action is visible in the first viewport at 390 × 844 and at 1440 × 900;
3. the hero visual for the breakpoint is the art-directed source, not a scaled one;
4. section padding equals `--space-section`;
5. content never exceeds 1312 at 1920;
6. every interactive target is at least 44 on touch widths;
7. the stays/leaves pairing is adjacent;
8. reduced motion removes all movement except the menu crossfade.

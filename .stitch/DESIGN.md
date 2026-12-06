# Design System: IPA Builder v1.1.0 — Flagship macOS Studio (V2)
**Project ID:** 7937926692812616692

## 1. Visual Theme & Atmosphere (Apple Design Award Standard)
IPA Builder v1.1.0 is engineered as a **Flagship Native macOS Developer Studio** — uniting the physical tactility of **Apple macOS Liquid Glass / Transmit**, the fast command ergonomics of **Raycast**, and the calm architectural clarity of **Craft & Linear**.

- **Zero "Web SaaS Wrapper" Artifacts:** No flat web header bars, no repetitive box-inside-box card clutter, and no generic thin-line icon packs. Traffic lights nest directly inside a full-height translucent frosted sidebar; the main canvas opens directly into a native macOS Unified Toolbar with contextual breadcrumbs and a centered `⌘K` command pill.
- **Physical Optical Depth:** Every surface sits within a tangible 4-layer light model:
  1. **Art-Directed Studio Wallpaper** — rich, low-noise optical depth clearly visible through frosted layers (never dead flat grey or sterile plain white).
  2. **Translucent Frosted Glass Planes** — `.ultraThinMaterial` paired with directional top-down surface sheen, `0.75pt` top-left specular hairline bevels, and subtle contact grounding.
  3. **De-Boxed Editorial Flow** — secondary form sections use crisp typographic headings, generous negative space, and hairline dividers rather than redundant nested boxes.
  4. **Visual Heartbeat (`App Icon Adaptive Ambient Glow`)** — subtle, low-saturation ambient halo sampled from the active iOS project's App Icon tints the Overview Hero zone, giving every app its own calm studio presence.

## 2. Color Palette & Roles

### Dark Appearance — Obsidian Glass Studio
* **Obsidian Wallpaper Base (`#0B0E14`):** Deep mineral obsidian studio canvas with restrained warm copper-amber (`#8C5230`) and deep sapphire-slate (`#1D3557`) refracted light folds.
* **Frosted Obsidian Glass (`#141821` at 58% opacity + ultra-thin blur):** Primary cards and floating command surfaces with crisp `0.75px` top-lit specular rim (`#FFFFFF` at 20% → 5%).
* **Recessed Carbon Console (`#090C11` at 62% opacity):** Deep recessed terminal logs, effective build telemetry strips, and segmented tracks.
* **Alabaster Ink (`#F5F7FA`):** Primary headings, active navigation titles, KPI metrics.
* **Cool Pewter (`#9BA5B7`):** Secondary descriptions, metadata captions, bundle IDs.
* **Crafted Studio Cobalt — Fill (`#2684FF`):** Primary top-lit CTA buttons (`开始打包`, `前往打包`) and active pipeline indicators.
* **Specular Sky Cobalt — Readable Foreground (`#7CC7FF`):** Lifted optical highlight for icons, links, and active indicators over dark frosted glass.
* **Warm Studio Copper-Amber (`#F4A24A`):** Secondary warm craft accent for Git dirty states and precision highlights.

### Light Appearance — Warm Ceramic Liquid Glass
* **Sunlit Ceramic Alabaster (`#F3F1EC`):** Architectural morning-light studio wallpaper with soft travertine, warm champagne (`#E7DFD3`), and pale sky-mist (`#DDE7F3`) glass folds.
* **Luminous Porcelain Glass (`#FFFFFD` at 74% opacity + ultra-thin blur):** Elevated primary cards with dual optical bevel (pure `#FFFFFF` inner top highlight + cool slate `#142036` at 11% outer `0.75px` border + whisper-soft contact shadow).
* **Warm Linen Recessed Well (`#F7F5F0` at 78% opacity):** Inner Bento metric tiles and default signing summary trays.
* **Deep Graphite Ink (`#151922`):** Primary headings and metrics.
* **Muted Slate Ink (`#555F73`):** Secondary captions, field labels, and telemetry hints.
* **Deep Studio Cobalt (`#1664D8`):** High-contrast light-mode CTA fill and active navigation accent.

### Semantic Status Accents
* **Verified Emerald (`#2EC88A` dark / `#0E9F6E` light):** Matched profiles, build success, passed IPA audit rules.
* **Crafted Amber (`#F5A524` dark / `#D97706` light):** Uncommitted Git edits, expiring certificates, non-blocking warnings.
* **Signal Coral (`#F25C66` dark / `#DC2626` light):** Missing signing capabilities, build errors, blocked checks.

## 3. Typography Rules
* **Display & Hero Metrics — `Plus Jakarta Sans` (cascading to `PingFang SC`):** Hero titles (`22px Bold`, `-0.02em` tracking), page headers (`17px Bold`), section titles (`15px SemiBold`), KPI numerals (`22px Bold`, strict tabular numerals).
* **Interface & Body — `Inter` (optical size axis + `PingFang SC`):** Sidebar labels (`13.5px Medium/SemiBold`), controls & prose (`13px Regular/Medium`), single-line status pills (`12px Medium`).
* **Developer Telemetry & Logs — `JetBrains Mono` (cascading to `PingFang SC`):** Bundle IDs, Schemes, Git commit hashes, durations, file sizes, and syntax-highlighted `xcodebuild` logs (`12px–12.5px`, tabular digits).

## 4. Component Stylings & Tactile Craft
* **Unified macOS Toolbar:** Transparent full-bleed toolbar integrating contextual breadcrumbs (`AppName / 模块`), a centered frosted `⌘K` Quick Command trigger capsule, and right-aligned utility/queue controls.
* **Tactile Buttons:** Continuous corners (`10px`), top `1px` inner specular sheen + subtle vertical luminance gradient (`+4%` top to `-3%` bottom) + whisper contact shadow on primary Studio Cobalt CTAs; crisp spring scale (`0.985`) on press.
* **Crafted Iconography & 3D Studio Artwork:**
  * *Tier 1 Brand Anchors:* Custom crafted multi-layered icons (sidebar modules, 4 packaging types, 5 build pipeline medallions) + cohesive bespoke studio illustrations for welcome, IPA drop zone, signing vault, and empty states.
  * *Tier 2 Micro Controls:* Uniformly weighted SF Symbols (`12px–14px`) for copy, search, close, and chevrons.
* **Motion & Ritual:** Shimmer skeleton loaders during project scanning and IPA inspection; luminous animated progress rail connecting 5 pipeline stages; spring-animated Artifact Ready handoff banner on build completion.

## 5. Layout Principles
* **Window Geometry:** Native macOS `NavigationSplitView` (`min 1060×700`, default `1280×820`) with a fluid `256px` frosted sidebar and spacious `22px` canvas padding.
* **De-Boxed Hierarchy:** Eliminate nested boxes where hairline dividers and `18px–22px` vertical rhythm communicate structure more cleanly; reserve elevated glass cards for primary visual anchors.
* **Strict Single-Line Pill & Narrow-Window Integrity:** Every status badge, pill, and compact button uses single-line lock (`no wrap`) and 3-tier vertical layout inside 2-column cards so `1060px` viewports stay razor-sharp.

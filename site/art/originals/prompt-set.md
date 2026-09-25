You are the illustrator for ajo.dev, the website of "Ajo", a small web platform with four layers: Ajo (a UI library), Ajo Kit (an application framework), Ajo Engine (a sealed JavaScript runtime) and Ajo Server (a self-hosted server). The site is a minimalist, elegant, dreamy storybook set by the sea at night. It must feel peaceful, refined and quietly magical — never cartoonish, never busy, never "game asset".

Attached references:
1. style-reference-lighthouse.png — the APPROVED STYLE. Match its rendering exactly across the whole set: soft gouache and watercolor washes, fine ink contours, matte slate-blue surfaces, and REAL gilded gold-leaf details. Same lighting (a warm gilded light source inside the scene, cool moonlit blue ambience), same level of detail, same brush texture, same camera height (slightly below eye level, gentle 3/4 view).
2. Material palette: softly lit slate-blue wall (#8f95b1 lit, #546384, #3a4c72, #2f3d5c shadow), satin champagne GOLD metal (specular #f6ecd8 / #e4d1b1, body #cdb68d / #b7a380, bronze shadows #988466 / #69583f), navy (#343d57, #49526d), near-black (#1d212e) and ivory (#ece0d4).

Non-negotiable quality rules for EVERY image:
- GOLD must read as real polished/satin metal or gold leaf: bright specular highlights, champagne body, bronze shadows, a subtle brushed sheen. Never flat yellow, never mustard, never orange, never a flat yellow cone.
- BLUES are matte, softly lit, bevelled surfaces like the reference wall — never flat digital blue, never saturated royal blue.
- Light beams and glows must be delicate and translucent: soft gilded rays that fade gradually into transparency, not solid shapes.
- TRANSPARENT BACKGROUND with a real alpha channel. The subject floats: its base (water, sand, seagrass) dissolves softly into transparency. Edges must be CLEAN: no color fringing, no red/cyan halos, no dark or white matte outlines, no checkerboard, no leftover background color. Soft falloffs must be done with alpha, not with a colored glow.
- No text, letters, numbers, logos, signatures, borders or frames anywhere.
- Calm negative space: the subject occupies roughly the central 62% of the canvas, centered, with its visual ground line at about 78% of the height, so the vignettes line up when placed side by side.
- A few small gilded four-point stars and a sliver of moon are welcome as recurring motifs, sparingly.

Create these images with your image generation tool (use the attached lighthouse as the style reference each time; generate as separate images):

1. vignette-ajo.png — square. "Ajo — the interface". A graceful paper kite shaped like an application window, flying above a small sand dune with seagrass at the water's edge. The kite is a softly rounded rectangle of ivory paper with a slate-blue title bar holding three tiny gilded dots, and inside it a few simple interface elements (a small picture frame with a mountain, two text lines, a rounded toggle switch and a small gilded button). Its gilded string curves down to the dune; its tail is a line of small slate-blue and ivory bows. Light breeze, a couple of stars.

2. vignette-kit.png — square. "Ajo Kit — the framework". A tiny harbor of connected modules: a small wooden pier on stilts over calm water linking three little cabins (like beach huts with slate-blue walls and gilded roof trims) by short rope bridges. One cabin shows a window with a page layout, one holds neat stacked crates/drawers (data), one flies a small ivory pennant (live updates). Gilded lanterns on posts along the pier, their reflections shimmering in the water.

3. vignette-engine.png — square. "Ajo Engine — the runtime". A compact brass-and-gold clockwork mechanism (interlocking gears, a small flywheel, a tiny piston) resting on wet sand at the waterline, carefully sealing a rolled parchment scroll inside a clear glass bottle closed with a cork and a gilded wax seal — a message in a bottle, sealed and ready to sail. Small shells and seagrass around. The gold and brass must look like real polished metal.

4. vignette-server.png — square. "Ajo Server — the host". Redraw the lighthouse from the style reference for this set: a small, graceful lighthouse on a rocky islet with seagrass, whose tower is subtly built from stacked slate-blue server rack units (tiny gilded indicator lights, vent slits, drive bays), with a gilded lantern room at the top. Its beam is a delicate, translucent fan of gilded light fading softly into transparency (not a solid cone). Calm water with gold reflections.

5. vignette-cloves.png — square. "Cloves — shared behavior". A single garlic bulb (ajo means garlic) resting on the sand, rendered as a precious object: ivory papery skin with faint slate-blue veins and delicate gold-leaf edges, with three separated cloves beside it, each clove finely gilded. A tiny sprig of seagrass and a small shell nearby. Simple, elegant, calm.

6. path-docs.png — LANDSCAPE, wide (3:2 or wider). "The path to the shore": a winding sandy footpath through low dunes and seagrass leading toward the sea, where the same lighthouse stands far away on a headland under a crescent moon and a few gilded stars. The scene is wide and airy, a horizontal vignette whose left, right and bottom edges dissolve softly into transparency and whose sky fades into transparency at the top (so the page background shows through). Keep it quiet, with lots of calm sky.

Save every final PNG at full resolution into the current working directory with exactly those file names (copy them from wherever your image tool stores them; do not downscale, crop or recompress). Verify each file has an alpha channel (PNG color type 6) and report, for every file: absolute path, pixel dimensions, and whether its corners are fully transparent. If an image fails a rule (fringing, flat yellow, opaque background), regenerate that image before finishing.

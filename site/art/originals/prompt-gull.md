Use your built-in image generation tool ($imagegen) to create ONE sprite sheet image, then save it into the current working directory.

Use case: illustration-story
Asset type: animation frames for a small bird in a painted website illustration (it will be shown about 30 px wide, animated)
Input images:
  Image 1 (gull-reference.png): SUBJECT and STYLE reference — the exact seagull to animate, cropped and enlarged from the painting. Match its species, proportions, colors and brushwork: white head and body, soft blue-grey back and wing coverts, darker slate primaries with a thin dark wing edge, small yellow-orange bill with a dark tip, dark eye, warm rim light from the lower left. Gouache/watercolor storybook style with fine ink contours.
  Image 2 (style-reference-lighthouse.png): overall STYLE reference only (painting technique and palette). Do not copy its subject.
Primary request: a horizontal strip of 8 animation frames of this same gull in flight, seen from the side, flying to the RIGHT (beak pointing right in every frame, like the reference).
Frames, left to right, each centered in its own equal-width cell:
  1. gliding: wings spread level and straight, slightly swept back
  2. wingbeat — wings raised high above the body (upstroke top)
  3. wingbeat — wings halfway, moving down
  4. wingbeat — wings fully down below the body (downstroke bottom)
  5. wingbeat — wings halfway, moving up
  6. landing flare: body tilted up about 30°, wings raised and spread forward to brake, tail fanned, legs lowered
  7. touchdown: body almost upright, wings high and half-folded, feet reaching down
  8. perched, wings just folded, standing on nothing (feet at the bottom of the cell)
Composition/framing: 8 equal square cells in one row (canvas about 2048 x 256 or wider), one gull per cell, the SAME gull at the SAME scale in every frame, generous empty space around each bird, birds never touching or overlapping cell borders. No grid lines, no numbers, no labels, no ground, no perch, no shadow.
Background: genuinely TRANSPARENT (real alpha channel). No checkerboard, no background color, no vignette.
Constraints: consistent identity, proportions, colors and lighting across all 8 frames; clean edges with no color fringing or halos; no text; no watermark.

Save the final PNG at full resolution as gull-frames.png in the current working directory (copy it from wherever the image tool stores it; do not resize or recompress). Then print its absolute path, its pixel size, and whether it has a real alpha channel with transparent corners. If the frames are inconsistent, the background is not transparent, or any bird faces left, regenerate once before finishing.

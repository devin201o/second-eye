# Second Eye

An iPhone camera app that scans the live view, automatically finds regions that follow established photography composition rules, and draws a box around each so the user can frame it.

## Goal

The user opens the camera and moves the phone around. The app analyzes the feed on-device and shows boxes around regions that score well on known composition rules. A box can cover a small part of the scene (a corner that needs zoom, or a crop). Each box is labeled with the rule it satisfies and the zoom it needs, so the user learns why the shot works. The user then frames/zooms in, or taps a box to save that crop from the full 48MP photo.

## Principles

- **Rule-based, not taste-based.** A box exists because a stated, checkable composition rule scores well. Not because a model thinks the image is pretty.
- **Automatic.** Boxes appear without a tap. This separates the app from Pixel Camera Coach (button-driven, cloud) and from overlay-grid apps (no analysis).
- **On-device and real-time.** No cloud, no upload, no waiting.
- **Teaches as it goes.** The rule label on each box is part of the product.
- **Stable.** A box must not jitter. It uses hysteresis + smoothing so it appears only after scoring well for ~0.5 s and stays steady across small hand movements.

## Target

- Device: iPhone 17 (base model). Rear: 48MP wide and 48MP ultra-wide. No telephoto lens, so zoom beyond 1x is a crop of 48MP.
- OS: iOS 27.2.1.
- Stack: Swift, SwiftUI, AVFoundation, Vision (add Accelerate/`vImage` only if profiling shows a bottleneck).
- Primary scanning camera: **1x 48MP wide** (better sensor, sharper corners, no ultra-wide distortion). Optional 0.5x ultra-wide toggle later.

## Build order

1. **Phase 1 — Still-photo scorer (first):** Pure Swift scoring module (`CGImage`/`CVPixelBuffer` in → scored boxes out) + test harness that runs on 20–30 real photos and renders annotated images (photo + drawn boxes + rule/score breakdown) into an `out/` folder to judge by eye and tune weights before touching the camera.
2. **Phase 2 — Live viewfinder (v1a):** `AVCaptureSession` (1x wide) + throttled Vision pipeline (5–10 fps) + stabilized box overlay with rule & zoom labels.
3. **Phase 3 — 48MP crop capture (v1b):** Tap a box (or shutter) to capture a 48MP `AVCapturePhotoOutput` frame and save the exact cropped region. Must explicitly opt in to 48MP (select a 48MP-capable format and set `maxPhotoDimensions` on both `AVCapturePhotoOutput` and `AVCapturePhotoSettings`; default is ~12MP) and verify on base iPhone 17.

## Scoring approach

1. Grab frames from `AVCaptureVideoDataOutput`, throttled to 5–10 fps (Phase 1 feeds still `CGImage`s into the same engine).
2. Extract scene features once per frame:
   - Subjects: peaks of the attention saliency heat map (`GenerateAttentionBasedSaliencyImageRequest`), on the whole image and on 5 overlapping tiles (quadrants + center) so small subjects are found. Plus objectness boxes and face boxes (`DetectFaceRectanglesRequest`). Complete objects come from `VNGenerateForegroundInstanceMaskRequest` (the Swift version fails with `requestCancelled` on macOS 27.0.1) and rank first, because people mean the whole person, group or car, not its most striking part. Do not use the attention `salientObjects` boxes: they are far too loose. Tile results are relative to the tile. Each subject gets a prominence score (heat + contrast with its surroundings); keep the top 3.
   - Horizon: a strong, wide horizontal-edge peak opens the gate. `DetectHorizonRequest` only lowers the score when it reports a tilt: in our probe its confidence was always `1.0`, and it can return `nil` for a level horizon.
   - Downsampled 128×128 edge/saliency maps with plain Swift loops for crop-level checks (switch to `vImage` / integral images only if profiling says so).
3. **Hybrid candidate generation (~20–35 crops):** Construct crops directly from detected subject centers (placing each subject on Thirds power points or Center at 1–2 scales), **plus ~3–5 fixed candidates** (centered + horizon-line crops) so horizon-only and symmetry shots still get candidates when saliency has no clear peak. Start with `4:3` and `1:1`; add `3:2`, `16:9`, `4:5` later.
4. Score each candidate per rule from 0 to 1, then `score = best placement rule (thirds, center/symmetry, horizon, diagonal, leading lines, verticals) × quality`, where quality is the weighted mean of prominence and clean edges. Not a plain sum: thirds and center exclude each other. All tunable numbers live in `Weights`.
5. Suppress overlapping boxes (NMS / IoU), keep the best 1–2.
6. Stabilize over time (`Stabilizer`): match boxes across frames by IoU against all scored candidates, smooth coordinates with EMA, show after 0.4 s, hold 0.8 s through dropouts, replace only when clearly better. Numbers live in `Stabilizer.Settings`. Live video alternates between one saliency tile and the foreground mask (`LiveAnalyzer`) at up to 5 fps, about 90 ms per frame on the iPhone 17. All five tiles, or a tile plus the mask, took 120 ms. The preview shows the full frame (aspect-fit) with the same rotation as the analyzed frames, so boxes only need scaling.

## Rules

### v1 batch 1: easy to compute

1. **Rule of thirds:** Subject center near a thirds power point (0.333 / 0.667).
2. **Center placement and symmetry:** Subject near center, plus left/right mirror similarity.
3. **Horizon (conditional):** Only applies when our horizontal-edge scan finds a strong peak (so indoor shots aren't penalized). Tilt near 0° (no angle from Vision counts as level), and estimated horizon height near a thirds line or the middle.
4. **Negative space and clean edges:** Subject is not clipped by the crop border, faces have headroom, and the surrounding margin has low edge/saliency energy (computed on the 128×128 map).

### v1 batch 2: medium

5. **Golden ratio / phi grid** (0.382 / 0.618): Offered as an optional mode/toggle instead of running alongside Rule of Thirds (their power points are only 4.9% apart and would fight over the same box).
6. **Golden spiral:** Focal point at the spiral's eye, four orientations.
7. **Golden triangle.**
8. **Diagonals (built):** One long straight edge tilted 15 to 65 degrees, the same side brighter along its whole length (chance alignments in clutter fail this). Scores how much of the crop the line spans. Capped below the other rules.
9. **Fill the frame.** Postponed: rare in CADB (3%) and rated low.
10. **Leading lines (built, moved up from "Later"):** Tilted lines from different directions that end at one point inside the crop, and make up a good share of all tilted lines (in clutter, some lines always meet by chance). Two lines are enough when little else is tilted, like the rails of a track. The only rule that skips the clean edges check, because such lines run out of the picture.
11. **Verticals (built):** Two or more distinct upright edges that run through most of the crop. Capped low, because people rate these photos only average.

### Later: hard

Frame within a frame, layers and depth, rule of odds, curves (S-curve), triangles. Several need line or object detection. Work on these only after v1 is solid.

## Out of scope

- Aesthetic scoring (`CalculateImageAestheticsScoresRequest`). Set aside on purpose. It rates overall visual appeal (color, light, texture), which is separate from composition. Revisit after v1.
- Photo editing, social features, cloud backend, video, viewpoint advice (low/high angle).

## Working notes

- Check rule changes against photos that people judged: `audit/cadb.py` (composition types of whole photos) and `audit/gaic.py` (rated crops). Tune on GAIC `train`, confirm on `test`. Both datasets live in `datasets/` (git-ignored). Also check that the dull photos stay without boxes.
- Keep code simple. Each rule is one small scoring function with a tunable weight.
- Verify Swift Vision request names and availability against the installed Xcode SDK before coding.
- Validate small-crop scoring quality on real photos in Phase 1 before tuning live stabilization.

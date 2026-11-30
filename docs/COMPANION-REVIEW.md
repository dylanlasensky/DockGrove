# Pixel companion implementation

The current local revision replaces the cutout rig completely with coherent full-body pixel artwork. The owner approved publication with the DockGrove rebrand. All nine species load `app/Assets.xcassets/Companions/Companion-<slug>-pixel.imageset/<slug>-pixel.png`, a 4×4 atlas: eight walking poses (dragon flight), four idle poses (dragon hover), then settling, curling and two sleeping poses. Fractional grid boundaries are rounded and the occasional 313/314-pixel source cell is padded onto one common canvas. Every fixed cell must have clear transparent margins.

The renderer registers each complete silhouette horizontally and aligns each row to a common floor. Intentional within-stride lift is preserved, including the rabbit’s hop. A single crop and scale applies to the whole atlas. The native renderer caches sixteen nearest-filtered textures per animal and uses a small mesh for paw-planted head and tail movement. The three cats have individually illustrated markings, walking poses, blinks, a paw-wash and a curled sleeping pose.

Walking phase follows actual travel. Each species slows before reversing direction. The dragon uses a wingbeat while traveling and hovering and a grounded pose for a drink. A playroom care request sets a destination and a behavior on arrival. Food and water use the muzzle of the animal’s crouch to determine where it stands and which way it faces. A ribbon-ball toss sets its new resting spot as the play destination. Choosing the bed sends the companion home to sleep. Reduce Motion presents care interactions at their destinations immediately.

The playroom uses an illustrated cottage, wicker bed, separate food and water dishes, and a ribbon ball. The furnishings and the named controls below the room perform the same care actions. The Details panel holds the name editor and care meters. Personal names and care progress stay in the existing local preferences.

## Validation

`app/Scripts/CheckCompanionAssets.swift` validates all sixteen nonempty fixed cells per animal, two clear edge pixels, and identical cropped dimensions, plus 32 mirrored native render bounds per animal (288 total). Motion tests simulate five minutes per species with deterministic seeds and check bounded travel, varied activities, eased acceleration, stationary gait, braking before turns, hidden pause, manual Rest/Wake and Reduce Motion.

The native implementations live in `CompanionDrawing.swift`, `CompanionMotion.swift` and `CompanionSpriteKit.swift`. The native visual review fixture renders the playroom and its minimum-size Details layout in both appearances. The public companion gallery uses WebP derivatives of the same animal artwork. The website preview idles independently of the app’s autonomous simulation.

Run `DockGroveTests.testAssetCatalog` in Xcode to verify catalog lookup, color resolution, SpriteKit animation bounds, Reduce Motion/rest, and nine transparent GPU-rendered snapshots.

Verified on October 30, 2026: all nine SpriteKit snapshots contain visible artwork and transparency; five-minute simulations remain in bounds; texture reuse, Reduce Motion, and manual rest pass. The catalog resolves all 22 image sets and 20 palette colors in both appearances.

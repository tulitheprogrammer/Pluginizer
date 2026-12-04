# Thumbnail Discovery

Image selection from plugin bundle `Contents/Resources/` directories.

## Thumbnail Selection

Priority hierarchy (both Swift and Rust implementations match):

1. `snapshot@2x.png` or `snapshot@2x.jpg` — highest-res, common in modern VST3
2. `snapshot.png` / `snapshot.jpg`
3. Any file whose name contains "snapshot" (case-insensitive)
4. `icon.png` / `icon.jpg` (case-insensitive)
5. Largest image ≥ 16 KB (avoids tiny toolbar icons)
6. Largest image overall (no minimum size)

## Search Function

`findThumbnail` is called by [[scanning]] after reading Info.plist. Returns `nil`/`None` if no image is found or Resources/ doesn't exist.

## Format-Specific Behavior

Standard bundles and Waves bundles differ in thumbnail support.

- Standard bundles (VST3, AU, CLAP): search `Contents/Resources/` inside the bundle
- Waves bundles: skip thumbnail search (Resources/ holds component assets, not previews)

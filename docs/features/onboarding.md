# Feature onboarding (product tips)

Spotlight tips for empty-transcript obtain flows and the echo → record → assess practice loop.

## Behavior

- Tips use short coach-mark overlays on real controls (learn-by-doing: tap the highlight to act).
- Progress is stored locally in the settings DB (global tip JSON + per-`mediaId` empty-transcript keys).
- Empty-transcript tips resolve **per media item**; practice tips are global.
- Home Import and Craft actions have no coach-mark overlays or automatic tip sequence. Existing stored Home-tip progress is retained for compatibility.
- Settings → About → **Reset product tips** clears all tip progress after confirmation.
- Overlay package choice and host wiring live under `lib/features/onboarding/`; see ADR-0069.

## v1 tip catalog

| Tip id | Surface |
|--------|---------|
| `home.import` / `home.craft` | Retired; no Home overlays |
| `player.empty_transcript.local` | Extract (else Add subtitle) |
| `player.empty_transcript.youtube` | Fetch transcript CTA |
| `player.echo` / `player.record` / `player.assess` | Transport + shadow toolbar |

## Related

- Spec: `specs/034-feature-onboarding/`
- ADR: [0069-feature-onboarding-showcaseview.md](../decisions/0069-feature-onboarding-showcaseview.md)

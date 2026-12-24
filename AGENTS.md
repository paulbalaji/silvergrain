# Silvergrain

- Treat the [seven required RAW cameras](README.md#required-raw-cameras) as the camera support scope. Pause model-specific work on other bodies. Preserve general format support and historical measurements. A passing file from a related model or a different compression mode does not verify a target.
- Start every RAW parity iteration with the [rendering loop references](docs/reference-rendering.md#references-for-every-rendering-loop). Keep untouched import, controlled neutral and Develop results separate. [Reuse the dedicated SilvergrainReference catalogue](docs/reference-rendering.md#reuse-the-silvergrain-catalogue) and leave it open between batches.
- Use Zig for new application logic. Keep platform services at the native boundary. Run `Scripts/zig.sh test` and package with `Scripts/package.sh`.
- When changing features, shortcuts, setup or availability, update the affected README, website copy, roadmap and GitHub issues in the same change. Distinguish shipped behaviour from planned work.
- After visible app changes, run `Scripts/screenshots.sh`, inspect both captures and refresh the shared assets when the pictured UI changes. Follow [the capture guide](docs/screenshots.md). Keep personal photographs, catalogue data, paths and presets out of public assets.
- Check website changes on laptop, short, tablet and phone viewports. Verify both workspace choices, full-size links and build steps. Publish site changes when authorised and verify the live assets.
- On Paul's development Mac, update the installed app with `Scripts/install.sh` after local tests pass for an app change. Leave running sessions and user data intact.
- Track the Silvergrain processes you start during testing. Close them as soon as their checks finish, remove disposable catalogues and verify cleanup. Preserve any instances the user started.

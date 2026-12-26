# Workspace screenshots

The [National Park Service](https://www.nps.gov/glac/learn/photosmultimedia/photogallery.htm) makes these Glacier National Park photographs available in the public domain. Silvergrain shows a demonstration project with fictional filenames, collections, ratings and edits. The first photograph appears in Develop.

| Sample | Credit | Source |
|---|---|---|
| [Golden Valley](https://www.flickr.com/photos/glaciernps/51420895269/) | National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3ASunrise_in_Many_Glacier_%2851420895269%29.jpg) |
| [Oldman Lake](https://www.flickr.com/photos/glaciernps/29401926236/) | Jacob W. Frank, National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3ASunrise_Reflections_at_Oldman_Lake_%2829401926236%29.jpg) |
| [Fifty Mountain](https://www.flickr.com/photos/glaciernps/51421329695/) | National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3ASunset_at_a_Mountain_Meadow_%2851421329695%29.jpg) |
| [Grinnell](https://www.flickr.com/photos/glaciernps/43931388101/) | National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3AGrinnell_Glacier_%2843931388101%29.jpg) |
| [Mount Wilbur](https://www.flickr.com/photos/glaciernps/18996531294/) | Jacob W. Frank, National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3AMount_Wilbur_Sunrise_from_Swiftcurrent_Lake_%2818996531294%29.jpg) |
| [Apgar](https://www.flickr.com/photos/glaciernps/50248930332/) | National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3ASunrise_at_Lake_McDonald_%2850248930332%29.jpg) |
| [Clements](https://www.flickr.com/photos/glaciernps/20360541280/) | Jacob W. Frank, National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3AWildflowers_Below_Clements_Mountain_%2820360541280%29.jpg) |
| [Sun Road](https://www.flickr.com/photos/glaciernps/43211200684/) | National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3ASunset_from_Going-to-the-Sun_Road_%2843211200684%29.jpg) |
| [Saint Mary](https://www.flickr.com/photos/glaciernps/28999726906/) | Jacob W. Frank, National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3ASaint_Mary_Lake_Long_Exposure_Portrait_%2828999726906%29.jpg) |
| [Milky Way](https://www.flickr.com/photos/glaciernps/19928301093/) | Jacob W. Frank, National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3AFlowers_and_Milky_Way_%2819928301093%29.jpg) |
| [Howe Ridge](https://www.flickr.com/photos/glaciernps/25711252203/) | Jacob W. Frank, National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3APastel_Sunrise_over_Howe_Ridge_%2825711252203%29.jpg) |
| [Many Glacier](https://www.flickr.com/photos/glaciernps/19431136310/) | Jacob W. Frank, National Park Service | [Commons](https://commons.wikimedia.org/wiki/File%3AMany_Glacier_Valley_Sunrise_%2819431136310%29.jpg) |

## Refresh both surfaces

Run `Scripts/screenshots.sh` from the checkout on a Mac with the [build tools](../README.md#build). The first run downloads the twelve listed JPEGs into the ignored build directory and verifies SHA-256 before using them. Subsequent runs reuse those files.

The [capture tool](../Sources/Screenshots/Screenshots.swift) imports the samples into a disposable project and renders the real workspace in a separate window. It skips preset discovery and card monitoring. The inspector uses a fictional folder and omits camera serials. No desktop screenshot is taken.

Inspect both files under `website/screenshots/` before committing. Check for missing thumbnails, controls, histogram, rendering errors and unexpected metadata. Use a Retina display for the 2640 × 1660 captures. Keep the filenames stable so [the README](../README.md) and [the site](https://silvergrain.cc/) show the same views.

## Preview and publish the website

[Silvergrain.cc](https://silvergrain.cc/) serves only the static files in `website/`. Preview with `python3 -m http.server 8080 --directory website --bind 127.0.0.1`. The Cloudflare Worker configuration lives in `wrangler.jsonc`. Check the upload with `npx --yes wrangler@4.177.0 deploy --dry-run`. An authorised maintainer can publish the same directory by omitting `--dry-run`.

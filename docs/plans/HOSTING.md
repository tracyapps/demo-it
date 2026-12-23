# Hosting: plan

Decided 2026-12-22: demoit.app runs on Cloudflare Workers static assets, deployed by a push to `main`. The site is only files, so it costs nothing to serve. Prices below were checked on 2026-12-22.

| Idea | What it would need | Cost at a small size |
| --- | --- | --- |
| Today's site | Workers static assets | Free, unlimited requests |
| App downloads and update files | GitHub Releases, or R2 (Workers files stop at 25 MB each) | Free |
| Your own tutorials on expdesign.app | Nothing: upload the exported folder. Videos over 25 MB go in R2 | Free up to 10 GB |
| Hosted tutorials for other people | The same Worker plus R2 (video, images), D1 (who owns what) and sign-in | Free to start; Workers Paid is $5 a month if it outgrows the free limits |

R2 suits the videos because it charges for storage (about 1.5 to 2 cents per GB a month after 10 GB) and not for viewing. Cloudflare Stream isn't needed: it charges $5 per 1,000 minutes stored and $1 per 1,000 minutes watched, and the app already exports a ready-to-play MP4.

Hosted tutorials would be a bigger job than their hosting: accounts, deleting and exporting your data, handling abuse reports, storage limits, and a new privacy promise. The site says "Your recordings stay on your Mac", so uploading has to be a clear choice each time.

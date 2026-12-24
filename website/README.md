# demoit.app website

The home page is plain HTML and SCSS. Accounts, profiles and published tutorials are made by the code in `server/`: see [ACCOUNTS.md](ACCOUNTS.md). No page runs JavaScript in the browser, and nothing loads from anyone else's servers.

| To change | Edit |
| --- | --- |
| Words and markup | `public/index.html` |
| Styles | `scss/` (every color is in `_tokens.scss`, matched to `app/Brand.swift`) |
| Images and fonts | `public/images/`, `public/fonts/` (Days One, SIL Open Font License, `OFL.txt`) |
| Security and search settings | `public/_headers` |
| Cloudflare settings | `wrangler.jsonc` |

`public/css/` is built from the SCSS and isn't in Git.

## Work on it

```sh
cd website
npm install       # once
npm run watch     # rebuilds the CSS each time you save
npm run preview   # in a second tab: the site and accounts, at localhost:8787
npm test          # checks accounts, privacy and publishing
```

## Publish it

Push to `main`. Cloudflare builds and publishes it.

One-time setup, at [dash.cloudflare.com](https://dash.cloudflare.com):

1. **Workers & Pages** → **Create application** → **GitHub** → pick `demo-it`. If it isn't listed, give Cloudflare's GitHub app access to it.
2. Fill in:
   - **Project name:** `demo-it` (must match `name` in `wrangler.jsonc`)
   - **Production branch:** `main`
   - **Build command:** `npm run build`
   - **Deploy command:** `npm run deploy` (needs the setup in [ACCOUNTS.md](ACCOUNTS.md))
   - **Root directory** (may be under advanced settings): `website`
3. Save and deploy. The deploy connects demoit.app by itself. If it reports a DNS conflict, delete the old record for `demoit.app` under **DNS** and retry.
4. Optional: in **Settings** → **Builds** → **Build watch paths**, include `website/*`, so pushes that only touch the app don't rebuild the site.

## When it's time to announce it

Delete the `X-Robots-Tag: noindex` line in `public/_headers`. Until then the site is live but asks search engines not to list it.

## Things to know

- The headline is the logo drawn around live text. Its measurements are in `em`, so change the font size and everything follows. The word "it" has to stay at the end: the record button covers the dot of its i.
- The transcript example works through `:has()` and checkboxes. If you change its words, change the counts and lengths in the HTML too.
- Screenshots are crops from the app, with a light and dark pair where the app has both.
- `_headers` blocks scripts and outside files on the home page. The other pages get the same rules from `server/lib/security.js`. If you ever add either, allow it there or it won't load.

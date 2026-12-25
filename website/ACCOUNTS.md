# Accounts and profiles

How to switch accounts on, and how to look after them. The app's side is in [API.md](API.md).

| Where | What |
| --- | --- |
| `demoit.app/account` | Signing in, posts, profile, settings |
| `my.demoit.app/username` | A public profile and its public posts |
| `my.demoit.app/username/post-title` | A public post |
| `my.demoit.app/username/unlisted/…` | An unlisted post: only people with the link can find it |

Rules the code keeps:

- Published pages live on their own address (`my.`) and run no scripts, so nobody's page can reach anyone's account.
- New posts start as private and profiles start switched off. People choose to share.
- There's no JavaScript in the browser. Every button is a plain HTML form.

## Work on it

`npm run preview` runs the real thing on your computer with its own empty database. Sign-in codes are printed in the terminal, so nothing is emailed. `npm test` checks the promises that matter: privacy, ownership, deleting.

| To change | Edit |
| --- | --- |
| Words and markup | `server/views/` |
| Styles | `scss/_account.scss`, `_forms.scss`, `_people.scss` |
| Privacy and terms | `server/views/plain.js`. If the terms change in a way people should agree to, also change `TERMS_VERSION` in `server/data/profiles.js` |
| Limits and switches | `vars` in `wrangler.jsonc` |
| The database's shape | Add a new numbered file in `migrations/`. Never edit one that has been published |

## Switch it on (once)

All of this is at [dash.cloudflare.com](https://dash.cloudflare.com) and [resend.com](https://resend.com). If a deploy fails partway, the site that's already up stays up.

1. **Database.** Create a D1 database named `demoit`. Copy its ID into `database_id` in `wrangler.jsonc`. The ID isn't a secret.
2. **Files.** Turn on R2 and create a bucket named `demoit-files`. Leave public access off.
3. **Email.** In Resend, add the domain `demoit.app`, and add the DNS records it shows to Cloudflare. Then make an API key that can only send, and only from that domain.
4. **Deploying.** In the `demoit` Worker, under **Settings** → **Builds**:
   - Change the deploy command to `npm run deploy`. It updates the database, then publishes.
   - The API token that builds use can't change D1 databases unless you add that. Edit the token and add **Account → D1 → Edit**.
5. **Publish.** Merge into `main`. Pages that need an account say "Accounts aren't open yet" until step 6.
6. **Secrets.** In the Worker, under **Settings** → **Variables and Secrets**, add these with the type **Secret**:

   | Name | Value |
   | --- | --- |
   | `AUTH_SECRET` | A long random value. In Terminal: `openssl rand -base64 32`. Changing it later signs everyone out |
   | `RESEND_API_KEY` | The key from step 3 |
   | `INVITED_EMAILS` | Who can make an account, separated by commas |
   | `OWNER_EMAILS` | Who can open the Testers page, separated by commas. The first one gets the daily note |

7. Sign in at `demoit.app/account`.

## Later

- **Invite someone:** use the Testers page (below). `INVITED_EMAILS` still works too. People who already have an account don't need to stay on either list.
- **Open to everyone:** set `SIGNUPS` to `"open"`. Read the privacy and terms pages first.
- **Let search engines in:** set `SEARCH_ENGINES` to `"on"`. That's for `my.demoit.app`; the main site has its own setting in `public/_headers`. Unlisted pages are never listed.
- **Get reports by email:** put an address in `CONTACT_EMAIL`. It's shown on the privacy and terms pages, so use one you're happy to publish.

## Testers

People ask to test at `demoit.app/testing`. You invite them at `demoit.app/account/testers`, which only the addresses in `OWNER_EMAILS` can open. Everyone else gets "That page isn't here".

- **Invite** lets an address make an account and, if the box is ticked, emails them. The note is a good place for a download link.
- **Take back** stops an invitation that hasn't been used. It doesn't close an account.
- Once a day, if someone new asked, the first address in `OWNER_EMAILS` gets one short email.
- Requests are deleted after a year, and spam after 30 days. The privacy page says so: change both together (`server/lib/clean-up.js`).

Spam filtering is in `server/lib/spam.js`: a hidden field that only robots fill in, a check that the form wasn't sent within two seconds, a limit on links, the same words from several addresses, and five requests an hour from one place. Suspicious ones go to **Probably spam** instead of being thrown away. If too much gets through, the next step is Cloudflare Turnstile. It needs JavaScript and loads from Cloudflare, so the "no scripts" lines on the site would have to change.

## Reports

Reports are saved in the `report` table, and emailed if `CONTACT_EMAIL` is set. To see or act on them, open the D1 database's **Console** in Cloudflare and run one of these.

```sql
-- Newest reports
SELECT page, reason, details, reply_to FROM report ORDER BY created_at DESC LIMIT 20;

-- Hide a public post (use 0 instead of 1 to bring it back)
UPDATE post SET held = 1 WHERE slug = 'post-title' AND user_id = (SELECT user_id FROM profile WHERE username = 'username');

-- Hide an unlisted post, using the last part of its address
UPDATE post SET held = 1 WHERE link_key = 'the-last-part';

-- Hide a whole profile and all of its posts
UPDATE profile SET held = 1 WHERE username = 'username';
```

## If something's wrong

- **No email arrives:** check the address is in `INVITED_EMAILS`. The page looks the same either way, on purpose, so it can't be used to find out who has an account. Then check Resend's log.
- **"Error 1102" now and then:** the free plan gives each page 10 ms of processing, and signed-in pages may come close. Workers Paid ($5 a month when checked in December 2026) raises it.
- **Anything else:** the Worker's **Logs** in Cloudflare. They don't record email addresses.

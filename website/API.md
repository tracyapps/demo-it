# How the app publishes

For whoever builds the Mac app's side. Everything is under `https://demoit.app/api/v1`. For testing, run `npm run preview` and use `http://localhost:8787/api/v1`.

## Connect this Mac

The app never sees a password or email code. It opens a browser page, and gets a key back.

1. Make a random `verifier` (43 to 128 letters, numbers, or `-._~`) and a random `state` (8 to 128 letters, numbers, `-` or `_`).
2. Open `https://demoit.app/connect?challenge=…&state=…&device=…` in the browser (`ASWebAuthenticationSession` with the callback scheme `demoit` suits this).
   - `challenge` is the SHA-256 of the verifier, in base64url without `=`.
   - `device` is a name the person will recognize, up to 60 characters.
3. After they choose Connect, the page opens `demoit://connected?code=…&state=…`. Stop if `state` isn't the one you sent.
4. Within 5 minutes, `POST /token` with `{ "code", "verifier" }`. It answers `{ "token" }`, once.
5. Keep the token in the Keychain. Send it with everything below as `Authorization: Bearer …`.

`DELETE /token` disconnects. People can also disconnect a Mac on the website, and then every call answers 401 `signed_out`: forget the token and offer to connect again.

## Publish

1. `GET /me` for the username, `defaultVisibility`, storage and size limits. Offer the default, and always show who will be able to see the post before sending anything.
2. `POST /posts` with the tutorial (below). Nobody can see it yet. The answer lists the `files` to send.
3. Send the files.
4. `POST /posts/:id/publish`. The answer has the `url` to share, which is `null` for a private post, and `editUrl` for the website's editor. If a file is still needed, it answers 409 `files_missing` with a list.

Save `id` and `revision` in the project, so publishing again updates the same post.

**To update a post:** `PUT /posts/:id` with the whole tutorial and the last `revision` you saw. Then send every file that changed, and `POST …/publish` again. The words change as soon as you `PUT`, and each file as soon as it's sent.

If the post was edited on the website in the meantime, the `PUT` answers 409 `changed_elsewhere`. `GET /posts/:id` has the current words. Ask the person which version to keep, then `PUT` with the new `revision`.

### The tutorial

```json
{
  "title": "Reset your password",
  "visibility": "unlisted",
  "eyebrow": "Help",
  "intro": "Two quick steps.",
  "language": "en-US",
  "languageName": "English",
  "rtl": false,
  "durationMs": 18000,
  "width": 1080,
  "height": 1920,
  "video": true,
  "poster": true,
  "captions": true,
  "captionsAreSteps": false,
  "chapters": true,
  "steps": [
    { "title": "Open Settings", "instruction": "Press Command and comma.", "startMs": 0, "image": true, "alt": "The Settings window" }
  ],
  "transcript": [{ "title": "Open Settings", "text": "First, open settings." }]
}
```

Only `title` and either a video or one step are required. Everything is plain text, never HTML: the website makes the page. `visibility` is `public`, `unlisted` or `private`; leave it out to use the person's default, or to keep a post as it is.

### Files

| Name | When | How |
| --- | --- | --- |
| `poster.jpg` | `poster` is true | `PUT /posts/:id/files/poster.jpg` |
| `captions.vtt`, `chapters.vtt` | there's a video, and `captions` or `chapters` is true | the same |
| `step-1.jpg`, `step-2.jpg`… | that step's `image` is true. Numbered by position in `steps` | the same |
| `video.mp4` | `video` is true | in parts, below |

Send the file itself as the body, with a `Content-Length`. Pictures and captions can be up to 10 MB each.

The video goes in parts, so a dropped connection only costs one of them:

1. `POST /posts/:id/video` with `{ "size": bytes }`. It answers `{ "uploadId", "partSize", "parts" }`.
2. `PUT /posts/:id/video/:uploadId/1`, then `/2` and so on. Each is exactly `partSize` bytes, except the last. Keep each answer, `{ "part", "etag" }`.
3. `POST /posts/:id/video/:uploadId/finish` with `{ "parts": [ …those answers… ] }`.

## The rest

| Call | Answer |
| --- | --- |
| `GET /posts` | Published posts, newest first |
| `GET /posts/:id` | One post, its words, and any missing files |
| `DELETE /posts/:id` | Deletes it and its files, right away |

Problems come back as `{ "error": { "code", "message" } }`. The `message` is written for people, so the app can show it. A post that's never published is removed after 7 days.

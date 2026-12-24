// What the app talks to. API.md describes it for whoever builds the app's side.

import { Hono } from 'hono';
import { createPost, deletePost, fileNames, markReady, missingFiles, ownPost, postAddress, postsBy, recordFile, savePost, storageUsed } from '../data/posts.js';
import { profileOf } from '../data/profiles.js';
import { checkTutorial, FILE_NAMES, filesFor, VISIBILITIES } from '../lib/check.js';
import { address, allow, DAY, HOUR } from '../lib/limits.js';
import { randomKey, sha256 } from '../lib/random.js';

export const api = new Hono({ strict: false });

const PART = 50_000_000; // Cloudflare turns away anything over 100 MB, so videos come in pieces
const SMALL_FILE = 10_000_000;
const WORDS = 1_000_000;
const MOST_POSTS = 500;

const fail = (c, status, code, message, more) => c.json({ error: { code, message, ...more } }, status);
const length = (c) => Number(c.req.header('content-length') ?? NaN);

/** Reads JSON of a sensible size. Null if it's missing, too big or broken. */
async function readJSON(c) {
  if (!(length(c) <= WORDS)) return null;
  try { return await c.req.json(); } catch { return null; }
}

// MARK: - Connecting

/** Swaps the code from the "Connect" page for a key. The verifier proves it's the same app that asked. */
api.post('/token', async (c) => {
  if (!await allow(c.env, 'token-from', address(c), 30, HOUR)) return fail(c, 429, 'slow_down', 'Please wait a while and try again.');
  const body = await readJSON(c);
  const wrong = () => fail(c, 400, 'bad_code', 'That didn’t work. Choose Connect again.');
  if (typeof body?.code !== 'string' || typeof body.verifier !== 'string' || !/^[\w.~-]{43,128}$/.test(body.verifier)) return wrong();
  // Deleting it as it's read means it can only ever work once.
  const row = await c.env.DB.prepare('DELETE FROM app_code WHERE code_hash = ? RETURNING *').bind(await sha256(body.code)).first();
  if (!row || row.expires_at < Date.now()) return wrong();
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(body.verifier));
  const challenge = btoa(String.fromCharCode(...new Uint8Array(digest))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  if (challenge !== row.challenge) return wrong();
  const token = `demoit_${randomKey(48)}`;
  await c.env.DB.prepare('INSERT INTO app_token (id, user_id, token_hash, device, created_at, last_used_at) VALUES (?1, ?2, ?3, ?4, ?5, ?5)')
    .bind(crypto.randomUUID(), row.user_id, await sha256(token), row.device, Date.now()).run();
  return c.json({ token });
});

// Everything below needs that key.
api.use(async (c, next) => {
  const token = /^Bearer (demoit_[a-z0-9]{48})$/.exec(c.req.header('authorization') ?? '')?.[1];
  const row = token && await c.env.DB.prepare('SELECT id, user_id, last_used_at FROM app_token WHERE token_hash = ?').bind(await sha256(token)).first();
  if (!row) return fail(c, 401, 'signed_out', 'This Mac isn’t connected to an account. Connect it again.');
  if (row.last_used_at < Date.now() - DAY) await c.env.DB.prepare('UPDATE app_token SET last_used_at = ? WHERE id = ?').bind(Date.now(), row.id).run();
  c.set('tokenId', row.id);
  c.set('profile', await profileOf(c.env, row.user_id));
  await next();
});

api.delete('/token', async (c) => {
  await c.env.DB.prepare('DELETE FROM app_token WHERE id = ?').bind(c.get('tokenId')).run();
  return c.body(null, 204);
});

api.get('/me', async (c) => {
  const profile = c.get('profile');
  return c.json({
    username: profile.username, displayName: profile.display_name, profileIsOn: profile.is_public === 1,
    profileUrl: `${c.env.MY_ORIGIN}/${profile.username}`, defaultVisibility: profile.default_visibility,
    storage: { used: await storageUsed(c.env, profile.user_id), limit: Number(c.env.STORAGE_PER_PERSON_MB) * 1e6 },
    limits: { videoBytes: Number(c.env.VIDEO_LIMIT_MB) * 1e6, fileBytes: SMALL_FILE },
  });
});

// MARK: - Posts

const describe = async (c, post) => ({
  id: post.id, title: post.title, visibility: post.visibility, revision: post.revision, published: post.ready === 1,
  url: post.ready ? postAddress(c.env, c.get('profile'), post) : null, editUrl: `${c.env.SITE_ORIGIN}/account/posts/${post.id}`,
  files: filesFor(post.content), missing: await missingFiles(c.env, post),
});

api.get('/posts', async (c) => {
  const posts = await postsBy(c.env, c.get('profile').user_id);
  return c.json({ posts: posts.map((post) => ({ id: post.id, title: post.title, visibility: post.visibility, revision: post.revision,
    url: postAddress(c.env, c.get('profile'), post), updatedAt: new Date(post.updated_at).toISOString() })) });
});

api.post('/posts', async (c) => {
  const profile = c.get('profile');
  const body = await readJSON(c);
  const { problem, title, content } = checkTutorial(body);
  if (problem) return fail(c, 400, 'check_tutorial', problem);
  if (body.visibility !== undefined && !VISIBILITIES.includes(body.visibility)) return fail(c, 400, 'check_tutorial', 'Choose public, unlisted or private.');
  const { total } = await c.env.DB.prepare('SELECT count(*) AS total FROM post WHERE user_id = ?').bind(profile.user_id).first();
  if (total >= MOST_POSTS || !await allow(c.env, 'post', profile.user_id, 60, HOUR)) return fail(c, 429, 'too_many_posts', 'That’s a lot of posts. Delete some, or try again later.');
  const post = await createPost(c.env, profile.user_id, { title, content, visibility: body.visibility ?? profile.default_visibility });
  return c.json(await describe(c, post), 201);
});

// Always looks for the post among the person's own.
const findPost = async (c, next) => {
  const post = await ownPost(c.env, c.get('profile').user_id, c.req.param('id'));
  if (!post) return fail(c, 404, 'no_post', 'That post was deleted, or belongs to another account.');
  c.set('post', post);
  await next();
};
api.use('/posts/:id', findPost);
api.use('/posts/:id/*', async (c, next) => (c.get('post') ? next() : findPost(c, next)));

api.get('/posts/:id', async (c) => c.json({ ...await describe(c, c.get('post')), content: c.get('post').content }));

api.put('/posts/:id', async (c) => {
  const post = c.get('post');
  const body = await readJSON(c);
  const { problem, title, content } = checkTutorial(body);
  if (problem) return fail(c, 400, 'check_tutorial', problem);
  if (body.visibility !== undefined && !VISIBILITIES.includes(body.visibility)) return fail(c, 400, 'check_tutorial', 'Choose public, unlisted or private.');
  if (!await savePost(c.env, post, { title, content, visibility: body.visibility ?? post.visibility, revision: body.revision ?? -1 })) {
    return fail(c, 409, 'changed_elsewhere', 'This post was edited on the web since you last published it.', { revision: post.revision });
  }
  return c.json(await describe(c, await ownPost(c.env, post.user_id, post.id)));
});

api.delete('/posts/:id', async (c) => {
  await deletePost(c.env, c.get('post').id);
  return c.body(null, 204);
});

api.post('/posts/:id/publish', async (c) => {
  const post = c.get('post');
  const missing = await missingFiles(c.env, post);
  if (missing.length) return fail(c, 409, 'files_missing', 'Some files haven’t arrived yet.', { missing });
  await markReady(c.env, post);
  // Files an earlier version needed and this one doesn't.
  const needed = new Set(filesFor(post.content));
  for (const name of (await fileNames(c.env, post.id)).filter((file) => !needed.has(file))) {
    const row = await c.env.DB.prepare('DELETE FROM post_file WHERE post_id = ? AND name = ? RETURNING r2_key').bind(post.id, name).first();
    if (row) await c.env.FILES.delete(row.r2_key);
  }
  return c.json(await describe(c, await ownPost(c.env, post.user_id, post.id)));
});

// MARK: - Files

const newKey = (post, name) => `posts/${post.id}/${randomKey(12)}-${name}`;

const hasRoom = async (c, size) => await storageUsed(c.env, c.get('profile').user_id) + size <= Number(c.env.STORAGE_PER_PERSON_MB) * 1e6;
const full = (c) => fail(c, 413, 'storage_full', 'There isn’t enough space left in your account. Delete a post to make room.');

/** A quick look at a file's first bytes, so nothing is served as something it isn't. */
function looksRight(name, bytes) {
  if (name.endsWith('.jpg')) return bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff;
  const start = new TextDecoder().decode(bytes.subarray(0, 12));
  return name.endsWith('.vtt') ? /^\uFEFF?WEBVTT/.test(start) : start.slice(4, 8) === 'ftyp';
}

// Pictures and captions, in one go.
api.put('/posts/:id/files/:name', async (c) => {
  const name = c.req.param('name');
  if (!FILE_NAMES.test(name) || name === 'video.mp4') return fail(c, 404, 'unknown_file', 'That file name isn’t used in a tutorial.');
  if (!(length(c) > 0 && length(c) <= SMALL_FILE)) return fail(c, 413, 'file_too_big', 'Pictures and captions can be up to 10 MB each.');
  if (!await hasRoom(c, length(c))) return full(c);
  const bytes = new Uint8Array(await c.req.arrayBuffer());
  if (!looksRight(name, bytes)) return fail(c, 415, 'wrong_type', `${name} isn’t the kind of file its name says.`);
  const key = newKey(c.get('post'), name);
  await c.env.FILES.put(key, bytes);
  await recordFile(c.env, c.get('post').id, name, key, bytes.length);
  return c.body(null, 204);
});

// The video: start, send each part, finish.
api.post('/posts/:id/video', async (c) => {
  const size = (await readJSON(c))?.size;
  const most = Number(c.env.VIDEO_LIMIT_MB) * 1e6;
  if (!Number.isSafeInteger(size) || size < 12) return fail(c, 400, 'bad_size', 'Say how big the video is.');
  if (size > most) return fail(c, 413, 'file_too_big', `Videos can be up to ${c.env.VIDEO_LIMIT_MB} MB.`);
  // Starting again forgets an earlier try, so it doesn't count towards the limit.
  const { results: old } = await c.env.DB.prepare('DELETE FROM post_upload WHERE post_id = ? RETURNING r2_key, r2_upload_id').bind(c.get('post').id).all();
  for (const upload of old) await c.env.FILES.resumeMultipartUpload(upload.r2_key, upload.r2_upload_id).abort().catch(() => {});
  if (!await hasRoom(c, size)) return full(c);
  const key = newKey(c.get('post'), 'video.mp4');
  const upload = await c.env.FILES.createMultipartUpload(key);
  const id = crypto.randomUUID();
  await c.env.DB.prepare('INSERT INTO post_upload (id, post_id, r2_key, r2_upload_id, size, created_at) VALUES (?, ?, ?, ?, ?, ?)')
    .bind(id, c.get('post').id, key, upload.uploadId, size, Date.now()).run();
  return c.json({ uploadId: id, partSize: PART, parts: Math.ceil(size / PART) }, 201);
});

const findUpload = (c) => c.env.DB.prepare('SELECT * FROM post_upload WHERE id = ? AND post_id = ?').bind(c.req.param('upload'), c.get('post').id).first();
const noUpload = (c) => fail(c, 404, 'no_upload', 'That upload ended. Start the video again.');

api.put('/posts/:id/video/:upload/:part{[0-9]+}', async (c) => {
  const upload = await findUpload(c);
  if (!upload) return noUpload(c);
  const part = Number(c.req.param('part'));
  const parts = Math.ceil(upload.size / PART);
  const expected = part === parts ? upload.size - PART * (parts - 1) : PART;
  if (part < 1 || part > parts || length(c) !== expected) return fail(c, 400, 'bad_part', `Part ${part} should be ${expected} bytes.`);
  const { etag } = await c.env.FILES.resumeMultipartUpload(upload.r2_key, upload.r2_upload_id).uploadPart(part, c.req.raw.body);
  return c.json({ part, etag });
});

api.post('/posts/:id/video/:upload/finish', async (c) => {
  const upload = await findUpload(c);
  if (!upload) return noUpload(c);
  const sent = (await readJSON(c))?.parts;
  if (!Array.isArray(sent) || sent.some((part) => !Number.isInteger(part?.part) || typeof part.etag !== 'string')) return fail(c, 400, 'bad_part', 'List the parts that were sent.');
  let object;
  try {
    object = await c.env.FILES.resumeMultipartUpload(upload.r2_key, upload.r2_upload_id)
      .complete(sent.map(({ part, etag }) => ({ partNumber: part, etag })).sort((a, b) => a.partNumber - b.partNumber));
  } catch { return fail(c, 400, 'bad_part', 'Some of the video is missing. Send the missing parts again.'); }
  await c.env.DB.prepare('DELETE FROM post_upload WHERE id = ?').bind(upload.id).run();
  const start = new Uint8Array(await (await c.env.FILES.get(upload.r2_key, { range: { offset: 0, length: 12 } })).arrayBuffer());
  if (object.size !== upload.size || !looksRight('video.mp4', start)) {
    await c.env.FILES.delete(upload.r2_key);
    return fail(c, 415, 'wrong_type', 'That isn’t a complete MP4 video.');
  }
  await recordFile(c.env, c.get('post').id, 'video.mp4', upload.r2_key, object.size);
  return c.body(null, 204);
});

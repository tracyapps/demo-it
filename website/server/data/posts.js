// Reading and changing tutorials ("posts") in the database, and their files in R2.

import { filesFor, slugFrom } from '../lib/check.js';
import { randomKey } from '../lib/random.js';

const open = (row) => row && { ...row, content: JSON.parse(row.content) };

export async function postsBy(env, userId) {
  const { results } = await env.DB.prepare('SELECT * FROM post WHERE user_id = ? AND ready = 1 ORDER BY published_at DESC').bind(userId).all();
  return results.map(open);
}

export async function publicPostsBy(env, userId) {
  const { results } = await env.DB.prepare(`SELECT * FROM post WHERE user_id = ? AND ready = 1 AND held = 0 AND visibility = 'public'
    ORDER BY published_at DESC`).bind(userId).all();
  return results.map(open);
}

/** Always asks whose post it is, so nobody can open someone else's by its id. */
export async function ownPost(env, userId, id) {
  return open(await env.DB.prepare('SELECT * FROM post WHERE id = ? AND user_id = ?').bind(id, userId).first());
}

/** A post at its public address. Null for anything a visitor shouldn't see. */
export async function publicPost(env, userId, slug) {
  return open(await env.DB.prepare(`SELECT * FROM post WHERE user_id = ? AND slug = ? AND ready = 1 AND held = 0 AND visibility = 'public'`).bind(userId, slug).first());
}

/** A post at its unlisted address. The link keeps working if the post becomes public later. */
export async function linkedPost(env, userId, key) {
  return open(await env.DB.prepare(`SELECT * FROM post WHERE user_id = ? AND link_key = ? AND ready = 1 AND held = 0
    AND visibility IN ('public', 'unlisted')`).bind(userId, key).first());
}

export async function createPost(env, userId, { title, content, visibility }) {
  const id = crypto.randomUUID();
  const now = Date.now();
  const base = slugFrom(title);
  // "reset-your-password", then "reset-your-password-2"… and a random end if someone has many.
  for (const end of ['', '-2', '-3', '-4', '-5', `-${randomKey(6)}`]) {
    const row = await env.DB.prepare(`INSERT INTO post (id, user_id, slug, link_key, title, content, visibility, created_at, updated_at)
      VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8) ON CONFLICT (user_id, slug) DO NOTHING RETURNING id`)
      .bind(id, userId, base + end, randomKey(16), title, JSON.stringify(content), visibility, now).first();
    if (row) return ownPost(env, userId, id);
  }
  throw new Error('No free address for this title');
}

/** Saves new words. False if the post changed since `revision`, so nobody's edit is lost. */
export async function savePost(env, post, { title, content, visibility, revision }) {
  const row = await env.DB.prepare(`UPDATE post SET title = ?, content = ?, visibility = ?, revision = revision + 1, updated_at = ?
    WHERE id = ? AND user_id = ? AND revision = ? RETURNING id`)
    .bind(title, JSON.stringify(content), visibility, Date.now(), post.id, post.user_id, revision).first();
  return row !== null;
}

export async function markReady(env, post) {
  await env.DB.prepare('UPDATE post SET ready = 1, published_at = coalesce(published_at, ?1), updated_at = ?1 WHERE id = ?2').bind(Date.now(), post.id).run();
}

/** Makes a new unlisted link. The old one stops working at once. */
export async function newLink(env, post) {
  await env.DB.prepare('UPDATE post SET link_key = ? WHERE id = ? AND user_id = ?').bind(randomKey(16), post.id, post.user_id).run();
}

export async function deletePost(env, id) {
  const { results } = await env.DB.prepare('SELECT r2_key FROM post_file WHERE post_id = ?').bind(id).all();
  await deleteFiles(env, results.map((file) => file.r2_key));
  await env.DB.prepare('DELETE FROM post WHERE id = ?').bind(id).run();
}

/** Where people find a post, or null while it's private. */
export function postAddress(env, profile, post) {
  if (post.visibility === 'public') return `${env.MY_ORIGIN}/${profile.username}/${post.slug}`;
  if (post.visibility === 'unlisted') return `${env.MY_ORIGIN}/${profile.username}/unlisted/${post.link_key}`;
  return null;
}

// MARK: - Files

export async function deleteFiles(env, keys) {
  for (let i = 0; i < keys.length; i += 1000) await env.FILES.delete(keys.slice(i, i + 1000)); // R2 takes 1,000 at a time
}

export async function fileNames(env, postId) {
  const { results } = await env.DB.prepare('SELECT name FROM post_file WHERE post_id = ?').bind(postId).all();
  return results.map((file) => file.name);
}

export async function missingFiles(env, post) {
  const have = new Set(await fileNames(env, post.id));
  return filesFor(post.content).filter((name) => !have.has(name));
}

/** Bytes used by one person, counting videos that are still arriving. */
export async function storageUsed(env, userId) {
  const row = await env.DB.prepare(`SELECT
    (SELECT coalesce(sum(size), 0) FROM post_file JOIN post ON post.id = post_id WHERE user_id = ?1) +
    (SELECT coalesce(sum(size), 0) FROM post_upload JOIN post ON post.id = post_id WHERE user_id = ?1) AS used`).bind(userId).first();
  return row.used;
}

/** Puts a file in place, then removes the one it replaced. */
export async function recordFile(env, postId, name, key, size) {
  const before = await env.DB.prepare('SELECT r2_key FROM post_file WHERE post_id = ? AND name = ?').bind(postId, name).first();
  await env.DB.prepare(`INSERT INTO post_file (post_id, name, r2_key, size) VALUES (?1, ?2, ?3, ?4)
    ON CONFLICT (post_id, name) DO UPDATE SET r2_key = ?3, size = ?4`).bind(postId, name, key, size).run();
  if (before) await env.FILES.delete(before.r2_key);
}

const TYPES = { mp4: 'video/mp4', jpg: 'image/jpeg', vtt: 'text/vtt; charset=utf-8', webp: 'image/webp' };

/** Sends one of a post's files, including the parts of a video a player asks for. */
export async function sendPostFile(c, post, name, cache) {
  const file = await c.env.DB.prepare('SELECT r2_key FROM post_file WHERE post_id = ? AND name = ?').bind(post.id, name).first();
  return file ? sendFile(c, file.r2_key, name.split('.').pop(), cache) : c.notFound();
}

export async function sendFile(c, key, type, cache) {
  const asked = c.req.header('range');
  const object = await c.env.FILES.get(key, { onlyIf: c.req.raw.headers, range: asked ? c.req.raw.headers : undefined });
  if (!object) return c.notFound();
  const start = Number(/^bytes=(\d+)-/.exec(asked ?? '')?.[1] ?? 0);
  if (start >= object.size) return c.body(null, 416, { 'Content-Range': `bytes */${object.size}` }); // past the end
  const headers = { ETag: object.httpEtag, 'Cache-Control': cache, 'Accept-Ranges': 'bytes', 'Content-Type': TYPES[type] };
  if (!object.body) return c.body(null, 304, headers); // the visitor's copy is still good
  if (asked && object.range) {
    const from = object.range.offset ?? object.size - object.range.suffix;
    const length = object.range.length ?? object.size - from;
    return c.body(object.body, 206, { ...headers, 'Content-Range': `bytes ${from}-${from + length - 1}/${object.size}`, 'Content-Length': String(length) });
  }
  return c.body(object.body, 200, { ...headers, 'Content-Length': String(object.size) });
}

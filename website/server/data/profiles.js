// Reading and changing profiles, their pictures, and whole accounts.

import { deleteFiles } from './posts.js';

const open = (row) => row && { ...row, links: JSON.parse(row.links) };

export const TERMS_VERSION = '2026-12-24';

/** A profile by its address, or { movedTo } when that username was changed. */
export async function profileNamed(env, username) {
  const row = await env.DB.prepare('SELECT * FROM profile WHERE username = ? AND held = 0').bind(username).first();
  if (row) return open(row);
  const moved = await env.DB.prepare(`SELECT profile.username FROM old_username JOIN profile USING (user_id)
    WHERE old_username.username = ? AND held = 0`).bind(username).first();
  return moved && { movedTo: moved.username };
}

export const profileOf = async (env, userId) => open(await env.DB.prepare('SELECT * FROM profile WHERE user_id = ?').bind(userId).first());

/** Usernames someone else has, or had, are taken. Your own old ones aren't. */
async function taken(env, username, userId) {
  return await env.DB.prepare(`SELECT 1 FROM profile WHERE username = ?1 AND user_id <> ?2
    UNION SELECT 1 FROM old_username WHERE username = ?1 AND user_id <> ?2`).bind(username, userId).first() !== null;
}

/** False if the username was already taken. */
export async function createProfile(env, userId, { username, displayName }) {
  if (await taken(env, username, userId)) return false;
  const now = Date.now();
  const row = await env.DB.prepare(`INSERT INTO profile (user_id, username, display_name, terms_version, terms_agreed_at, created_at, updated_at)
    VALUES (?1, ?2, ?3, ?4, ?5, ?5, ?5) ON CONFLICT DO NOTHING RETURNING user_id`).bind(userId, username, displayName, TERMS_VERSION, now).first();
  return row !== null;
}

export async function saveProfile(env, userId, { displayName, bio, links, headerAlt, isPublic }) {
  await env.DB.prepare(`UPDATE profile SET display_name = ?, bio = ?, links = ?, header_alt = ?, is_public = ?, updated_at = ? WHERE user_id = ?`)
    .bind(displayName, bio, JSON.stringify(links), headerAlt, isPublic ? 1 : 0, Date.now(), userId).run();
}

export async function saveDefaultVisibility(env, userId, visibility) {
  await env.DB.prepare('UPDATE profile SET default_visibility = ? WHERE user_id = ?').bind(visibility, userId).run();
}

/** False if it was already taken. The old name stays theirs and sends visitors to the new one. */
export async function changeUsername(env, profile, username) {
  if (await taken(env, username, profile.user_id)) return false;
  try {
    await env.DB.batch([
      env.DB.prepare('DELETE FROM old_username WHERE username = ? AND user_id = ?').bind(username, profile.user_id),
      env.DB.prepare('INSERT INTO old_username (username, user_id) VALUES (?, ?)').bind(profile.username, profile.user_id),
      env.DB.prepare('UPDATE profile SET username = ?, updated_at = ? WHERE user_id = ?').bind(username, Date.now(), profile.user_id),
    ]);
    return true;
  } catch (error) {
    if (/UNIQUE/.test(error.message)) return false; // someone took it in the last instant
    throw error;
  }
}

// MARK: - Pictures

const PICTURES = {
  avatar: { column: 'avatar_key', width: 400, height: 400 },
  header: { column: 'header_key', width: 1600, height: 400 },
};
export const isPicture = (kind) => Object.hasOwn(PICTURES, kind);

/** Crops a picture to size and saves it as WebP, which drops hidden details such as location. False if it isn't a picture. */
export async function savePicture(env, profile, kind, file) {
  const { column, width, height } = PICTURES[kind];
  let picture;
  try {
    const { format } = await env.IMAGES.info(file.stream());
    if (!['image/jpeg', 'image/png', 'image/webp', 'image/heic', 'image/avif'].includes(format)) return false;
    const result = await env.IMAGES.input(file.stream()).transform({ width, height, fit: 'cover' }).output({ format: 'image/webp', quality: 82 });
    picture = await result.response().arrayBuffer();
  } catch (error) {
    console.error(JSON.stringify({ event: 'picture_failed', code: error.code }));
    return false;
  }
  const key = `profiles/${profile.user_id}/${crypto.randomUUID()}.webp`;
  await env.FILES.put(key, picture);
  await env.DB.prepare(`UPDATE profile SET ${column} = ?, updated_at = ? WHERE user_id = ?`).bind(key, Date.now(), profile.user_id).run();
  if (profile[column]) await env.FILES.delete(profile[column]);
  return true;
}

export async function removePicture(env, profile, kind) {
  const { column } = PICTURES[kind];
  await env.DB.prepare(`UPDATE profile SET ${column} = NULL, updated_at = ? WHERE user_id = ?`).bind(Date.now(), profile.user_id).run();
  if (profile[column]) await env.FILES.delete(profile[column]);
}

// MARK: - Leaving

/** Files first: if anything fails halfway, the account is still there to try again. The rest goes with the user row. */
export async function deleteAccount(env, userId) {
  const profile = await profileOf(env, userId);
  const { results } = await env.DB.prepare('SELECT r2_key FROM post_file JOIN post ON post.id = post_id WHERE user_id = ?').bind(userId).all();
  const uploads = await env.DB.prepare('SELECT r2_key, r2_upload_id FROM post_upload JOIN post ON post.id = post_id WHERE user_id = ?').bind(userId).all();
  for (const upload of uploads.results) await env.FILES.resumeMultipartUpload(upload.r2_key, upload.r2_upload_id).abort().catch(() => {});
  await deleteFiles(env, [...results.map((file) => file.r2_key), profile?.avatar_key, profile?.header_key].filter(Boolean));
  await env.DB.batch([
    env.DB.prepare('DELETE FROM tester WHERE email = (SELECT email FROM user WHERE id = ?)').bind(userId),
    env.DB.prepare('DELETE FROM user WHERE id = ?').bind(userId),
  ]);
}

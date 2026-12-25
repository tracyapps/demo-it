// Runs once a day. Removes what has expired, so nothing personal is kept longer than it's needed.

import { deletePost } from '../data/posts.js';
import { DAY } from './limits.js';

export async function cleanUp(env) {
  const now = Date.now();
  const iso = new Date(now).toISOString();
  await env.DB.batch([
    env.DB.prepare('DELETE FROM session WHERE expiresAt < ?').bind(iso),
    env.DB.prepare('DELETE FROM verification WHERE expiresAt < ?').bind(iso),
    env.DB.prepare('DELETE FROM app_code WHERE expires_at < ?').bind(now),
    env.DB.prepare('DELETE FROM rate_limit WHERE window_start < ? - window_ms').bind(now),
    // Spam after 30 days, and everyone else on the testers list after a year.
    env.DB.prepare(`DELETE FROM tester WHERE updated_at < CASE status WHEN 'spam' THEN ?1 ELSE ?2 END`).bind(now - 30 * DAY, now - 365 * DAY),
    // People who signed in but never finished making an account.
    env.DB.prepare('DELETE FROM user WHERE createdAt < ? AND id NOT IN (SELECT user_id FROM profile)').bind(new Date(now - 7 * DAY).toISOString()),
    // R2 drops the parts of an unfinished video by itself after 7 days.
    env.DB.prepare('DELETE FROM post_upload WHERE created_at < ?').bind(now - 7 * DAY),
  ]);
  // Tutorials whose upload never finished.
  const { results } = await env.DB.prepare('SELECT id FROM post WHERE ready = 0 AND updated_at < ? LIMIT 50').bind(now - 7 * DAY).all();
  for (const post of results) await deletePost(env, post.id);
  console.log(JSON.stringify({ event: 'cleaned_up', unfinished_posts: results.length }));
}

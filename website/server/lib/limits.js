// "Please wait before trying again."

import { fingerprint } from './random.js';

export const MINUTE = 60_000;
export const HOUR = 60 * MINUTE;
export const DAY = 24 * HOUR;

/** Counts one use of `what` by `who`. False once there have been `max` in the time given. */
export async function allow(env, what, who, max, time) {
  const now = Date.now();
  const row = await env.DB.prepare(`
    INSERT INTO rate_limit (key, window_start, window_ms, count) VALUES (?1, ?2, ?3, 1)
    ON CONFLICT (key) DO UPDATE SET
      count = CASE WHEN window_start <= ?2 - ?3 THEN 1 ELSE count + 1 END,
      window_start = CASE WHEN window_start <= ?2 - ?3 THEN ?2 ELSE window_start END
    WHERE window_start <= ?2 - ?3 OR count < ?4
    RETURNING count`).bind(await fingerprint(env, `${what}:${who}`), now, time, max).first();
  return row !== null;
}

/** Cloudflare sets this header itself, so visitors can't fake it. */
export const address = (c) => c.req.header('cf-connecting-ip') ?? 'unknown';

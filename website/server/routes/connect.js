// "Connect demo it on this Mac?" The app opens this page in a browser, so it never sees an email code.
// The steps are written out in API.md.

import { Hono } from 'hono';
import { whoIs } from '../lib/auth.js';
import { line } from '../lib/check.js';
import { MINUTE } from '../lib/limits.js';
import { randomKey, sha256 } from '../lib/random.js';
import { connectPage } from '../views/account.js';
import { message } from '../views/layout.js';
import { goSignIn } from './sign-in.js';

export const connect = new Hono({ strict: false });

const read = (values) => {
  const request = { challenge: line(values.challenge), state: line(values.state), device: line(values.device).slice(0, 60) || 'A Mac' };
  return /^[\w-]{43}$/.test(request.challenge) && /^[\w-]{8,128}$/.test(request.state) ? request : null;
};

const broken = (c) => c.html(message({ heading: 'That link is incomplete', text: 'Go back to demo it on your Mac and choose Connect again.' }), 400);

connect.get('/', async (c) => {
  const request = read(c.req.query());
  if (!request) return broken(c);
  const me = await whoIs(c);
  if (!me?.profile) return goSignIn(c, `/connect?${new URLSearchParams(request)}`);
  return c.html(connectPage({ ...me, request }));
});

connect.post('/', async (c) => {
  const request = read(await c.req.parseBody());
  if (!request) return broken(c);
  const me = await whoIs(c);
  if (!me?.profile) return goSignIn(c, `/connect?${new URLSearchParams(request)}`);
  const code = randomKey(40);
  await c.env.DB.prepare('INSERT INTO app_code (code_hash, user_id, challenge, device, expires_at) VALUES (?, ?, ?, ?, ?)')
    .bind(await sha256(code), me.user.id, request.challenge, request.device, Date.now() + 5 * MINUTE).run();
  return c.redirect(`demoit://connected?${new URLSearchParams({ code, state: request.state })}`, 303);
});

// Signing in with an email code, making an account, and signing out.

import { Hono } from 'hono';
import { deleteCookie, getCookie, setCookie } from 'hono/cookie';
import { createProfile, TERMS_VERSION } from '../data/profiles.js';
import { CODE_MINUTES, getAuth, passCookies, whoIs } from '../lib/auth.js';
import { isEmail, line, usernameProblem } from '../lib/check.js';
import { sendEmail } from '../lib/email.js';
import { address, allow, HOUR, MINUTE } from '../lib/limits.js';
import { codePage, emailPage, welcomePage } from '../views/sign-in.js';

export const signIn = new Hono({ strict: false });

const inviteOnly = (env) => env.SIGNUPS !== 'open';

// Between "email me a code" and typing it in, a short-lived cookie remembers the address and where to go next.
const cookieName = (env) => (env.SITE_ORIGIN.startsWith('https:') ? '__Host-demoit-start' : 'demoit-start');
const remember = (c, started) => setCookie(c, cookieName(c.env), JSON.stringify(started), {
  path: '/', httpOnly: true, sameSite: 'Lax', secure: c.env.SITE_ORIGIN.startsWith('https:'), maxAge: CODE_MINUTES * 60 });
const started = (c) => { try { return JSON.parse(getCookie(c, cookieName(c.env))) ?? {}; } catch { return {}; } };

/** The only places signing in can lead to, so a link can't send someone off to another site. */
export const safeNext = (next) => (typeof next === 'string' && (next === '/account/delete' || /^\/connect\?[\w=&%.~+-]+$/.test(next)) ? next : '/account');

export const goSignIn = (c, next) => { remember(c, { next: safeNext(next) }); return c.redirect('/account/sign-in', 303); };

/** Can this address get a code? */
async function welcome(env, email) {
  if (!inviteOnly(env)) return true;
  const invited = (env.INVITED_EMAILS ?? '').toLowerCase().split(/[\s,]+/).filter(Boolean);
  return invited.includes(email) || await env.DB.prepare('SELECT 1 FROM user WHERE email = ?').bind(email).first() !== null;
}

signIn.get('/sign-in', async (c) => {
  const me = await whoIs(c);
  if (me) return c.redirect(me.profile ? safeNext(started(c).next) : '/account/welcome');
  return c.html(emailPage({ email: started(c).email, inviteOnly: inviteOnly(c.env) }));
});

signIn.post('/sign-in', async (c) => {
  const email = line((await c.req.parseBody()).email).toLowerCase();
  const again = (text, status) => c.html(emailPage({ email, errors: { email: text }, inviteOnly: inviteOnly(c.env) }), status);
  if (!isEmail(email)) return again('Enter an email address like name@example.com.', 400);
  if (!await allow(c.env, 'code-from', address(c), 20, HOUR)
    || !await allow(c.env, 'code-minute', email, 1, MINUTE)
    || !await allow(c.env, 'code-hour', email, 5, HOUR)) return again('Please wait a minute or two before asking for another code.', 429);

  // Someone without an invitation sees the same next page, so this can't be used to find out who has an account.
  if (await welcome(c.env, email)) {
    const code = await getAuth(c.env).api.createVerificationOTP({ body: { email, type: 'sign-in' } });
    const sent = await sendEmail(c.env, {
      to: email, subject: `${code} is your demo it code`,
      text: `Your demo it code is ${code}\n\nType it in at ${c.env.SITE_ORIGIN} within ${CODE_MINUTES} minutes. It works once.\n\nIf you didn’t ask for this, you can ignore it. Nobody can sign in without the code.`,
    });
    if (!sent) return again('We couldn’t send the email just now. Please try again later.', 503);
  }
  remember(c, { email, next: safeNext(started(c).next) });
  return c.redirect('/account/code', 303);
});

signIn.get('/code', (c) => {
  const { email } = started(c);
  return email ? c.html(codePage({ email, inviteOnly: inviteOnly(c.env), minutes: CODE_MINUTES })) : c.redirect('/account/sign-in');
});

signIn.post('/code', async (c) => {
  const { email, next } = started(c);
  if (!email) return c.redirect('/account/sign-in', 303);
  const code = line((await c.req.parseBody()).code).replace(/\D/g, ''); // "123 456" is fine
  const again = (text, status) => c.html(codePage({ email, errors: { code: text }, inviteOnly: inviteOnly(c.env), minutes: CODE_MINUTES }), status);
  if (code.length !== 6) return again('Enter the six digits from the email.', 400);
  if (!await allow(c.env, 'try-from', address(c), 60, HOUR)) return again('Too many tries. Please wait an hour.', 429);
  try {
    const { headers } = await getAuth(c.env).api.signInEmailOTP({ body: { email, otp: code }, headers: c.req.raw.headers, returnHeaders: true });
    passCookies(c, headers);
  } catch (error) {
    if (!error.statusCode || error.statusCode >= 500) throw error;
    return again('That code didn’t work. Check it, or ask for a new one.', 400);
  }
  if (safeNext(next) === '/account') deleteCookie(c, cookieName(c.env), { path: '/', secure: c.env.SITE_ORIGIN.startsWith('https:') });
  return c.redirect('/account/welcome', 303); // goes straight on for people who already have a profile
});

signIn.get('/welcome', async (c) => {
  const me = await whoIs(c);
  if (!me) return c.redirect('/account/sign-in');
  if (me.profile) return c.redirect(safeNext(started(c).next));
  return c.html(welcomePage({ values: {}, my: c.env.MY_ORIGIN }));
});

signIn.post('/welcome', async (c) => {
  const me = await whoIs(c);
  if (!me) return c.redirect('/account/sign-in', 303);
  if (me.profile) return c.redirect('/account', 303);
  const form = await c.req.parseBody();
  const values = { displayName: line(form.displayName), username: line(form.username).toLowerCase() };
  const errors = {};
  if (!values.displayName || values.displayName.length > 80) errors.displayName = 'Enter a name to show, up to 80 characters.';
  const problem = usernameProblem(values.username);
  if (problem) errors.username = problem;
  if (form.terms !== 'yes') errors.terms = 'Agree to the terms to make an account.';
  if (!Object.keys(errors).length && !await createProfile(c.env, me.user.id, values)) errors.username = 'That username isn’t available. Choose another.';
  if (Object.keys(errors).length) return c.html(welcomePage({ values, errors, my: c.env.MY_ORIGIN }), 400);
  console.log(JSON.stringify({ event: 'account_created', terms: TERMS_VERSION }));
  return c.redirect(safeNext(started(c).next), 303);
});

/** Ends this browser's session. */
export async function signOut(c) {
  const { headers } = await getAuth(c.env).api.signOut({ headers: c.req.raw.headers, returnHeaders: true });
  passCookies(c, headers);
}

signIn.post('/sign-out', async (c) => { await signOut(c); return c.redirect('/', 303); });

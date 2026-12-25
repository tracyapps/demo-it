// demoit.app: the website, accounts and the app's upload service.

import { Hono } from 'hono';
import { address, allow, HOUR } from '../lib/limits.js';
import { isEmail, line, lines } from '../lib/check.js';
import { sameSiteForms, siteHeaders } from '../lib/security.js';
import { sendEmail } from '../lib/email.js';
import { message } from '../views/layout.js';
import { privacyPage, REASONS, reportPage, termsPage } from '../views/plain.js';
import { account } from './account.js';
import { api } from './api.js';
import { connect } from './connect.js';
import { signIn } from './sign-in.js';
import { testing } from './testing.js';

const SECRETS = ['AUTH_SECRET', 'RESEND_API_KEY', 'INVITED_EMAILS'];
const SETTINGS = ['DB', 'FILES', 'IMAGES', 'ASSETS', 'SITE_ORIGIN', 'MY_ORIGIN', 'SIGNUPS', 'SEARCH_ENGINES', 'EMAIL_FROM', 'CONTACT_EMAIL', 'OWNER_EMAILS',
  'EMAILS_PER_DAY', 'STORAGE_PER_PERSON_MB', 'VIDEO_LIMIT_MB'];

export const site = new Hono({ strict: false });

site.onError((error, c) => {
  console.error(JSON.stringify({ event: 'error', host: 'site', path: c.req.routePath, message: error.message }));
  if (c.req.path.startsWith('/api/')) return c.json({ error: { code: 'server_error', message: 'Something went wrong on our side. Try again in a minute.' } }, 500);
  return c.html(message({ heading: 'Something went wrong', text: 'It’s our fault, not yours. Please go back and try again in a minute.' }), 500);
});

// Pages made here. Everything else is a plain file from public/, which has its own rules in public/_headers.
const pages = new Hono({ strict: false });
pages.use(siteHeaders);
// Until the secrets are added (see ACCOUNTS.md), everything but plain pages says so instead of breaking.
pages.use(async (c, next) => {
  if (c.env.AUTH_SECRET || ['/privacy', '/terms'].includes(c.req.path)) return next();
  // Names the settings that are missing, to help with setup. Never shows a value, or a name we don't know (it could be a pasted secret).
  if (c.req.path.startsWith('/api/')) {
    const missing = SECRETS.filter((name) => !c.env[name]);
    const unknown = Object.keys(c.env).filter((name) => !SECRETS.includes(name) && !SETTINGS.includes(name)).length;
    return c.json({ error: { code: 'not_open', message: 'Accounts aren’t open yet.', missing, unknown } }, 503);
  }
  return c.html(message({ heading: 'Accounts aren’t open yet', text: 'We’re still setting them up. demo it works on your Mac without one.' }), 503);
});
pages.route('/api/v1', api); // the app signs its requests with a key, so it comes before the form check
pages.use(sameSiteForms);

pages.get('/privacy', (c) => c.html(privacyPage(c.env)));
pages.get('/terms', (c) => c.html(termsPage(c.env)));

pages.get('/report', (c) => c.html(reportPage({ values: { page: line(c.req.query('page')).slice(0, 300) }, my: c.env.MY_ORIGIN })));
pages.post('/report', async (c) => {
  const form = await c.req.parseBody();
  const values = { page: line(form.page), reason: line(form.reason), details: lines(form.details), email: line(form.email) };
  const errors = {};
  if (!values.page.startsWith(`${c.env.MY_ORIGIN}/`) || values.page.length > 300) errors.page = `Enter an address that starts with ${c.env.MY_ORIGIN}/`;
  if (!Object.hasOwn(REASONS, values.reason)) errors.reason = 'Choose what’s wrong with the page.';
  if (values.details.length > 1000) errors.details = 'Shorten the details to 1,000 characters.';
  if (values.email && !isEmail(values.email)) errors.email = 'Check the email address, or leave it empty.';
  if (!Object.keys(errors).length && !await allow(c.env, 'report', address(c), 10, HOUR)) errors.form = 'You’ve sent a lot of reports. Please wait an hour before sending another.';
  if (Object.keys(errors).length) return c.html(reportPage({ values, errors, my: c.env.MY_ORIGIN }), 400);

  await c.env.DB.prepare('INSERT INTO report (id, page, reason, details, reply_to, created_at) VALUES (?, ?, ?, ?, ?, ?)')
    .bind(crypto.randomUUID(), values.page, values.reason, values.details, values.email, Date.now()).run();
  if (c.env.CONTACT_EMAIL) {
    c.executionCtx.waitUntil(sendEmail(c.env, {
      to: c.env.CONTACT_EMAIL, replyTo: values.email || undefined, subject: 'A demo it page was reported',
      text: `${REASONS[values.reason]}\n\n${values.page}\n\n${values.details || 'No details given.'}\n\nHow to hide a page: see "Reports" in website/ACCOUNTS.md.`,
    }));
  }
  return c.html(message({ heading: 'Report sent', text: 'Thank you. A person will look at it.' }));
});

pages.route('/testing', testing);
pages.route('/account', signIn);
pages.route('/account', account);
pages.route('/connect', connect);

for (const path of ['/api', '/account', '/connect', '/privacy', '/terms', '/report', '/testing']) {
  site.all(path, (c) => pages.fetch(c.req.raw, c.env, c.executionCtx));
  site.all(`${path}/*`, (c) => pages.fetch(c.req.raw, c.env, c.executionCtx));
}
pages.notFound((c) => (c.req.path.startsWith('/api/')
  ? c.json({ error: { code: 'not_found', message: 'That isn’t here.' } }, 404)
  : c.html(message({ heading: 'That page isn’t here', text: 'The address may have a typo, or it may have been deleted.', link: { href: '/account', text: 'Go to your account' } }), 404)));
pages.onError(site.errorHandler);

site.all('*', (c) => c.env.ASSETS.fetch(c.req.raw));

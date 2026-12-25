// The public "I'm interested in testing" page.

import { Hono } from 'hono';
import { askToTest } from '../data/testers.js';
import { isEmail, line, lines } from '../lib/check.js';
import { address, allow, DAY, HOUR } from '../lib/limits.js';
import { looksLike, openedNow } from '../lib/spam.js';
import { message } from '../views/layout.js';
import { testingPage } from '../views/testers.js';

export const testing = new Hono({ strict: false });

const show = async (c, { values = {}, errors } = {}, status = 200) => c.html(testingPage({ values, errors, opened: await openedNow(c.env) }), status);

testing.get('/', (c) => show(c));

testing.post('/', async (c) => {
  const form = await c.req.parseBody();
  const values = { email: line(form.email).toLowerCase(), about: lines(form.about) };
  const errors = {};
  if (!isEmail(values.email)) errors.email = 'Enter an email address like name@example.com.';
  if (values.about.length > 500) errors.about = 'Shorten this to 500 characters.';
  if (Object.keys(errors).length) return show(c, { values, errors }, 400);

  const verdict = await looksLike(c.env, { opened: form.opened, trap: line(form.website), text: values.about });
  if (verdict === 'old') return show(c, { values, errors: { form: 'This page was open for more than a day. Your answers are still here, so please send them again.' } }, 400);
  if (!await allow(c.env, 'testing', address(c), 5, HOUR) || !await allow(c.env, 'testing', 'everyone', 300, DAY)) {
    return show(c, { values, errors: { form: 'We can’t take more requests right now. Please try again later.' } }, 429);
  }
  await askToTest(c.env, { ...values, spam: verdict === 'spam' });
  // The same answer for everyone, so it can't be used to find out who's on the list.
  return c.html(message({
    heading: 'You’re on the list',
    text: 'Thank you. We invite a few people at a time, and we’ll email you when it’s your turn. You won’t get anything else from us.',
    link: { href: '/roadmap', text: 'See what we’re working on' },
  }));
});

// The owner's page for inviting testers. To anyone else, it doesn't exist.

import { Hono } from 'hono';
import { emailInvitation, invite, invitedInSettings, isOwner, notSpam, removeSpam, removeTester, testers as everyone } from '../data/testers.js';
import { isEmail, line, lines } from '../lib/check.js';
import { testersPage } from '../views/testers.js';

export const testers = new Hono({ strict: false });

testers.use(async (c, next) => (isOwner(c.env, c.get('user').email) ? next() : c.notFound()));

const DONE = {
  sent: 'Invited, and the email is on its way.', quiet: 'Invited. No email was sent, so let them know yourself.',
  unsent: 'Invited, but the email didn’t go out. Let them know yourself.', already: 'They already had an invitation, so nothing was sent.',
  moved: 'Moved to the people who asked.', removed: 'Removed.', cleared: 'Spam deleted.',
};

const show = async (c, extra, status) => c.html(testersPage({
  profile: c.get('profile'), ...await everyone(c.env), inSettings: invitedInSettings(c.env), done: DONE[c.req.query('done')], ...extra }), status);
const finish = (c, done) => c.redirect(`/account/testers?done=${done}`, 303);

testers.get('/', (c) => show(c));

testers.post('/invite', async (c) => {
  const form = await c.req.parseBody();
  const values = { email: line(form.email).toLowerCase(), note: lines(form.note), send: form.send === 'yes' };
  const errors = {};
  if (!isEmail(values.email)) errors.email = 'Enter an email address like name@example.com.';
  if (values.note.length > 1000) errors.note = 'Shorten the note to 1,000 characters.';
  if (Object.keys(errors).length) return show(c, { values, errors }, 400);
  if (!await invite(c.env, values.email)) return finish(c, 'already');
  if (!values.send) return finish(c, 'quiet');
  return finish(c, await emailInvitation(c.env, values.email, values.note) ? 'sent' : 'unsent');
});

testers.post('/not-spam', async (c) => { await notSpam(c.env, line((await c.req.parseBody()).email)); return finish(c, 'moved'); });
testers.post('/remove', async (c) => { await removeTester(c.env, line((await c.req.parseBody()).email)); return finish(c, 'removed'); });
testers.post('/clear-spam', async (c) => { await removeSpam(c.env); return finish(c, 'cleared'); });

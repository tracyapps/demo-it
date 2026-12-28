// People who want to test demo it, and who has been invited.

import { sendEmail } from '../lib/email.js';
import { DAY } from '../lib/limits.js';

/** The installer that invitations link to. scripts/release.sh changes it to each new version. */
export const INSTALLER = 'https://github.com/tracyapps/demo-it/releases/download/v0.1.1/demo-it-0.1.1.dmg';

const addresses = (list) => (list ?? '').toLowerCase().split(/[\s,]+/).filter(Boolean);

/** The people who can open the Testers page: the OWNER_EMAILS secret. */
export const isOwner = (env, email) => addresses(env.OWNER_EMAILS).includes(email.toLowerCase());

/** Invited in the INVITED_EMAILS secret, or from the Testers page. */
export async function isInvited(env, email) {
  return addresses(env.INVITED_EMAILS).includes(email)
    || await env.DB.prepare(`SELECT 1 FROM tester WHERE email = ? AND status = 'invited'`).bind(email).first() !== null;
}
export const invitedInSettings = (env) => addresses(env.INVITED_EMAILS).length;

/** Saves a request. Asking twice changes nothing, unless the first try was taken for spam. */
export async function askToTest(env, { email, about, spam }) {
  const now = Date.now();
  // Robots send the same words from many addresses.
  const repeated = about.length > 20 && await env.DB.prepare('SELECT 1 FROM tester WHERE about = ? AND email <> ?').bind(about, email).first() !== null;
  await env.DB.prepare(`
    INSERT INTO tester (email, about, status, created_at, updated_at) VALUES (?1, ?2, ?3, ?4, ?4)
    ON CONFLICT (email) DO UPDATE SET about = excluded.about, status = excluded.status, updated_at = excluded.updated_at
    WHERE tester.status = 'spam' AND excluded.status = 'interested'`).bind(email, about, spam || repeated ? 'spam' : 'interested', now).run();
}

/** Lets someone make an account. False if they were already invited. */
export async function invite(env, email) {
  const row = await env.DB.prepare(`
    INSERT INTO tester (email, status, created_at, updated_at) VALUES (?1, 'invited', ?2, ?2)
    ON CONFLICT (email) DO UPDATE SET status = 'invited', updated_at = ?2 WHERE tester.status <> 'invited'
    RETURNING email`).bind(email, Date.now()).first();
  return row !== null;
}

export const emailInvitation = (env, email, note) => sendEmail(env, {
  to: email, replyTo: env.CONTACT_EMAIL || undefined, subject: 'You’re invited to test demo it',
  text: [
    'You’re invited to test demo it, a Mac app for recording your screen and sharing it as a captioned video or a step-by-step page.',
    note,
    `Download the app: ${INSTALLER}\nYou need a Mac with macOS 26 or later.`,
    `Make your account with this email address: ${env.SITE_ORIGIN}/account/sign-in\nThere’s no password. We email you a code each time you sign in.`,
    'If you weren’t expecting this, you can ignore it.',
  ].filter(Boolean).join('\n\n'),
});

export const notSpam = (env, email) => env.DB.prepare(`UPDATE tester SET status = 'interested', updated_at = ? WHERE email = ? AND status = 'spam'`).bind(Date.now(), email).run();
export const removeTester = (env, email) => env.DB.prepare('DELETE FROM tester WHERE email = ?').bind(email).run();
export const removeSpam = (env) => env.DB.prepare(`DELETE FROM tester WHERE status = 'spam'`).run();

/** Everyone on the list, oldest request first. `joined` is 1 once they have an account. */
export async function testers(env) {
  const { results } = await env.DB.prepare(`
    SELECT tester.*, EXISTS (SELECT 1 FROM user JOIN profile ON user_id = user.id WHERE user.email = tester.email) AS joined
    FROM tester ORDER BY created_at LIMIT 1000`).all();
  return { interested: results.filter((t) => t.status === 'interested'), spam: results.filter((t) => t.status === 'spam'), invited: results.filter((t) => t.status === 'invited') };
}
export const waiting = (env) => env.DB.prepare(`SELECT count(*) AS n FROM tester WHERE status = 'interested'`).first('n');

/** Once a day, tells the owner if someone new asked. One email however many there are, with nobody's details in it. */
export async function tellOwner(env) {
  const [owner] = addresses(env.OWNER_EMAILS);
  if (!owner) return;
  const n = await env.DB.prepare(`SELECT count(*) AS n FROM tester WHERE status = 'interested' AND created_at >= ?`).bind(Date.now() - DAY).first('n');
  if (n) await sendEmail(env, { to: owner, subject: `${n} new ${n === 1 ? 'person wants' : 'people want'} to test demo it`, text: `See who, and invite them: ${env.SITE_ORIGIN}/account/testers` });
}

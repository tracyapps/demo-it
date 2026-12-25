// Basic spam filtering for the "I'm interested in testing" form. No puzzles, no scripts and no outside service.
// Nothing is thrown away: anything that looks wrong goes under "Probably spam" on the Testers page,
// because autofill and assistive technology can look like a robot too.

import { DAY } from './limits.js';
import { fingerprint } from './random.js';

const TOO_FAST = 2000;
const same = (a, b) => a.length === b.length && [...a].reduce((difference, letter, i) => difference | (letter.charCodeAt(0) ^ b.charCodeAt(i)), 0) === 0;

/** Goes in a hidden field: when the form was opened, sealed so it can't be made up. */
export async function openedNow(env, now = Date.now()) {
  return `${now}.${await fingerprint(env, `form:${now}`)}`;
}

/** How long the form was open in milliseconds, or null if the field is missing or was made up. */
async function timeOpen(env, opened) {
  const [time, seal] = String(opened ?? '').split('.');
  if (!/^\d{13}$/.test(time) || !seal || !same(seal, await fingerprint(env, `form:${time}`))) return null;
  return Date.now() - Number(time);
}

/** 'fine', 'spam', or 'old' when the form was open for more than a day and should be sent again. */
export async function looksLike(env, { opened, trap, text }) {
  const open = await timeOpen(env, opened);
  if (open > DAY) return 'old';
  const links = text.match(/https?:\/\/|www\./gi)?.length ?? 0;
  const robot = open === null || open < TOO_FAST // no person is that quick
    || trap !== ''                               // filled in a field that people can't see
    || links > 1 || /<a\s|\[url/i.test(text);    // one link is fine: people show their work
  return robot ? 'spam' : 'fine';
}

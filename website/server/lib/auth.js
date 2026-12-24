// Sign-in. Better Auth looks after codes and sessions; this file only sets it up.
// Its own web addresses are never exposed. Our pages call it directly.

import { betterAuth } from 'better-auth';
import { emailOTP } from 'better-auth/plugins';
import { fingerprint } from './random.js';

const DAY = 60 * 60 * 24;
export const CODE_MINUTES = 10;

let auth;
export function getAuth(env) {
  if (!auth) {
    if (!env.AUTH_SECRET || env.AUTH_SECRET.length < 32) throw new Error('AUTH_SECRET is missing or shorter than 32 characters');
    const secure = env.SITE_ORIGIN.startsWith('https:');
    auth = betterAuth({
      appName: 'demo it',
      baseURL: env.SITE_ORIGIN,
      secret: env.AUTH_SECRET,
      database: env.DB,
      telemetry: { enabled: false },
      logger: { disabled: true }, // its messages can include email addresses
      session: { expiresIn: DAY * 30, updateAge: DAY },
      advanced: {
        // "__Host-" makes browsers keep this cookie to demoit.app alone. my.demoit.app never gets it.
        cookiePrefix: secure ? '__Host-demoit' : 'demoit',
        useSecureCookies: false, // would put its own prefix in front of ours; "secure" is set below instead
        defaultCookieAttributes: { secure, httpOnly: true, sameSite: 'lax', path: '/' },
        ipAddress: { disableIpTracking: true },
      },
      // Don't keep a note of which browser someone uses.
      databaseHooks: { session: { create: { before: async (session) => ({ data: { ...session, userAgent: '', ipAddress: '' } }) } } },
      plugins: [emailOTP({
        otpLength: 6,
        expiresIn: CODE_MINUTES * 60,
        allowedAttempts: 5,
        storeOTP: { hash: (code) => fingerprint(env, `code:${code}`) },
        // We send the email ourselves (routes/sign-in.js), so we can say so when it fails.
        async sendVerificationOTP() { throw new Error('Not used'); },
      })],
    });
  }
  return auth;
}

/** The signed-in person and their profile. `profile` is null until they finish setting up. */
export async function whoIs(c) {
  const { response, headers } = await getAuth(c.env).api.getSession({ headers: c.req.raw.headers, returnHeaders: true });
  passCookies(c, headers); // keeps an active session from running out
  if (!response) return null;
  const profile = await c.env.DB.prepare('SELECT * FROM profile WHERE user_id = ?').bind(response.user.id).first();
  return { user: response.user, session: response.session, profile };
}

export function passCookies(c, headers) {
  for (const cookie of headers.getSetCookie()) c.header('set-cookie', cookie, { append: true });
}

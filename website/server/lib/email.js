// Sends plain-text email with Resend. True if it was accepted.

import { allow, DAY } from './limits.js';

export async function sendEmail(env, { to, subject, text, replyTo }) {
  // On your own computer there's no key, so the email is printed in the terminal instead.
  if (!env.RESEND_API_KEY && env.SITE_ORIGIN.startsWith('http://localhost')) {
    console.log(`\n--- Email to ${to}: ${subject}\n${text}\n---`);
    return true;
  }
  if (!await allow(env, 'emails', 'everyone', Number(env.EMAILS_PER_DAY), DAY)) {
    console.error(JSON.stringify({ event: 'email_daily_limit' }));
    return false;
  }
  try {
    const response = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      signal: AbortSignal.timeout(8000),
      headers: { Authorization: `Bearer ${env.RESEND_API_KEY}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ from: env.EMAIL_FROM, to, subject, text, ...(replyTo && { reply_to: replyTo }) }),
    });
    if (!response.ok) console.error(JSON.stringify({ event: 'email_failed', status: response.status }));
    return response.ok;
  } catch (error) {
    console.error(JSON.stringify({ event: 'email_failed', error: error.name }));
    return false;
  }
}

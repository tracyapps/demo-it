// Unguessable names, and one-way fingerprints of things we shouldn't store as they are.

const text = new TextEncoder();
const hex = (buffer) => [...new Uint8Array(buffer)].map((byte) => byte.toString(16).padStart(2, '0')).join('');

// No l, o, 0 or 1, which are easy to misread.
const letters = 'abcdefghijkmnpqrstuvwxyz23456789';

/** Each character adds 5 bits, so 16 can't be guessed. */
export function randomKey(length) {
  return [...crypto.getRandomValues(new Uint8Array(length))].map((byte) => letters[byte % 32]).join('');
}

/** For long random values, such as the app's keys. */
export async function sha256(value) {
  return hex(await crypto.subtle.digest('SHA-256', text.encode(value)));
}

/** For guessable values, such as email addresses: can't be worked out without AUTH_SECRET. */
export async function fingerprint(env, value) {
  const key = await crypto.subtle.importKey('raw', text.encode(env.AUTH_SECRET), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return hex(await crypto.subtle.sign('HMAC', key, text.encode(value)));
}

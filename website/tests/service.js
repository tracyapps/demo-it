// Starts a private copy of the service for the tests, and talks to it like a browser or the app would.

import { execFileSync, spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

export async function start(port, vars = {}) {
  const state = mkdtempSync(join(tmpdir(), 'demoit-test-'));
  const sql = (command) => JSON.parse(execFileSync('npx', ['wrangler', 'd1', 'execute', 'DB', '--local', '--persist-to', state, '--json', '--command', command], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }))[0].results;
  execFileSync('npx', ['wrangler', 'd1', 'migrations', 'apply', 'DB', '--local', '--persist-to', state], { stdio: 'ignore' });

  const child = spawn('node', ['scripts/preview.js'], { env: { ...process.env, PORT: String(port), STATE: state, PREVIEW_VARS: JSON.stringify(vars) }, stdio: ['ignore', 'pipe', 'pipe'], detached: true });
  let log = '';
  const ready = new Promise((resolve, reject) => {
    const read = (data) => { log += data; if (log.includes('Ready on')) resolve(); };
    child.stdout.on('data', read);
    child.stderr.on('data', read);
    child.on('exit', () => reject(new Error(log)));
  });
  await ready;

  const site = `http://localhost:${port}`;
  const my = `http://my.localhost:${port}`;

  /** One request. Pass `form` for a web form, `json` or `body` for the app. */
  const send = (address, { method, headers = {}, form, json, body } = {}) => new Promise((resolve, reject) => {
    const url = new URL(address);
    if (form) { body = new URLSearchParams(form).toString(); headers = { 'content-type': 'application/x-www-form-urlencoded', origin: site, ...headers }; }
    if (json) { body = JSON.stringify(json); headers = { 'content-type': 'application/json', ...headers }; }
    const data = body === undefined ? undefined : Buffer.from(body);
    const req = request({ host: '127.0.0.1', port, path: url.pathname + url.search, method: method ?? (data ? 'POST' : 'GET'),
      headers: { host: url.host, ...headers, ...(data && { 'content-length': data.length }) } }, (res) => {
      const chunks = [];
      res.on('data', (chunk) => chunks.push(chunk));
      res.on('end', () => {
        const bytes = Buffer.concat(chunks);
        const text = bytes.toString();
        resolve({ status: res.statusCode, headers: res.headers, bytes, text, json: () => JSON.parse(text) });
      });
    });
    req.on('error', reject);
    req.end(data);
  });

  /** A browser with its own cookies. */
  const browser = () => {
    const cookies = new Map();
    const go = async (path, options = {}) => {
      const cookie = [...cookies].map(([name, value]) => `${name}=${value}`).join('; ');
      const response = await send(path.startsWith('http') ? path : site + path, { ...options, headers: { ...(cookie && { cookie }), ...options.headers } });
      for (const line of response.headers['set-cookie'] ?? []) {
        const [, name, value] = /^([^=]+)=([^;]*)/.exec(line);
        if (value && !/max-age=0/i.test(line)) cookies.set(name, value); else cookies.delete(name);
      }
      return response;
    };
    return { go, cookies };
  };

  const lastCode = async (email) => {
    for (let i = 0; i < 40; i++) {
      const code = [...log.matchAll(new RegExp(`Email to ${email}: (\\d{6})`, 'g'))].at(-1)?.[1];
      if (code) return code;
      await new Promise((done) => setTimeout(done, 50));
    }
    throw new Error(`No code for ${email}`);
  };

  /** Signs in with a real code. With a username, finishes making the account too. */
  const person = async (email, username) => {
    const me = browser();
    await me.go('/account/sign-in', { form: { email } });
    await me.go('/account/code', { form: { code: await lastCode(email) } });
    if (username) await me.go('/account/welcome', { form: { displayName: username.toUpperCase(), username, terms: 'yes' } });
    return me;
  };

  const stop = async () => {
    child.removeAllListeners('exit');
    const gone = new Promise((done) => child.on('exit', done));
    process.kill(-child.pid, 'SIGTERM'); // the preview and everything it started
    await gone;
    rmSync(state, { recursive: true, force: true });
  };
  return { site, my, send, browser, lastCode, person, sql, stop, log: () => log };
}

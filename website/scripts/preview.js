// Runs the whole service on your own computer, with its own empty database.
//   http://localhost:8787      the website and accounts (sign-in codes are printed here in the terminal)
//   http://my.localhost:8787   profiles and tutorials
// Anyone can make an account here. Nothing is sent, and nothing touches the real site.

import { spawn } from 'node:child_process';

const port = process.env.PORT ?? '8787';
const settings = {
  SITE_ORIGIN: `http://localhost:${port}`,
  MY_ORIGIN: `http://my.localhost:${port}`,
  SIGNUPS: process.env.SIGNUPS ?? 'open',
  AUTH_SECRET: 'only-for-previews-on-this-computer',
  ...JSON.parse(process.env.PREVIEW_VARS ?? '{}'),
};
const wrangler = spawn(process.execPath, ['node_modules/wrangler/bin/wrangler.js', 'dev', '--port', port, '--infer-origin-from-routes=false', '--test-scheduled',
  ...(process.env.STATE ? ['--persist-to', process.env.STATE] : []),
  ...Object.entries(settings).flatMap(([name, value]) => ['--var', `${name}:${value}`])],
{ stdio: ['ignore', 'inherit', 'inherit'] });
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => wrangler.kill('SIGTERM'));
wrangler.on('exit', (code) => process.exit(code ?? 0));

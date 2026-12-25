// The front door. Every page request arrives here and is sent on by its address.

import { tellOwner } from './data/testers.js';
import { cleanUp } from './lib/clean-up.js';
import { people } from './routes/people.js';
import { site } from './routes/site.js';

export default {
  fetch(request, env, ctx) {
    const { host } = new URL(request.url);
    if (host === new URL(env.MY_ORIGIN).host) return people.fetch(request, env, ctx);
    if (host === new URL(env.SITE_ORIGIN).host) return site.fetch(request, env, ctx);
    return new Response('Not found', { status: 404 });
  },

  // Runs once a day (see "triggers" in wrangler.jsonc).
  scheduled(event, env, ctx) {
    ctx.waitUntil(cleanUp(env));
    ctx.waitUntil(tellOwner(env));
  },
};

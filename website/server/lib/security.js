// Rules sent with every page the server makes. public/_headers does the same job for the plain files.

const BASE = {
  'X-Content-Type-Options': 'nosniff',
  'Strict-Transport-Security': 'max-age=31536000',
  'Permissions-Policy': 'camera=(), microphone=(), geolocation=()',
};

// Only our own pictures, video, styles and fonts. No scripts at all.
const policy = (forms) => `default-src 'none'; img-src 'self'; media-src 'self'; style-src 'self'; font-src 'self'; `
  + `base-uri 'none'; form-action ${forms}; frame-ancestors 'none'`;

const set = (c, headers) => { for (const [name, value] of Object.entries(headers)) if (!c.res.headers.has(name)) c.res.headers.set(name, value); };

export const siteHeaders = async (c, next) => {
  await next();
  set(c, {
    ...BASE,
    // "demoit:" lets the "Connect" page hand its answer back to the app.
    'Content-Security-Policy': policy(`'self' demoit:`),
    'Referrer-Policy': 'same-origin',
    'Cache-Control': 'private, no-store',
    'X-Robots-Tag': 'noindex',
  });
};

export const peopleHeaders = async (c, next) => {
  await next();
  set(c, {
    ...BASE,
    'Content-Security-Policy': policy(`'none'`),
    'Referrer-Policy': 'no-referrer', // unlisted links don't leak to the sites a page links to
    'Cache-Control': 'no-cache',
    ...(c.env.SEARCH_ENGINES !== 'on' && { 'X-Robots-Tag': 'noindex' }),
  });
};

/** Forms only work when they're sent from our own pages. */
export const sameSiteForms = async (c, next) => {
  if (c.req.method === 'POST' && c.req.header('origin') !== c.env.SITE_ORIGIN) return c.text('This form was sent from another website, so it was ignored.', 403);
  await next();
};

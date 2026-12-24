// my.demoit.app: published profiles and tutorials. Read-only, and it knows nothing about who is signed in.

import { Hono } from 'hono';
import { linkedPost, publicPost, publicPostsBy, sendFile, sendPostFile } from '../data/posts.js';
import { profileNamed } from '../data/profiles.js';
import { peopleHeaders } from '../lib/security.js';
import { message } from '../views/layout.js';
import { profilePage, tutorialPage } from '../views/people.js';

export const people = new Hono({ strict: false }); // /name and /name/ are the same page

people.use(peopleHeaders);

// Private, hidden, deleted and never-existed all look the same from outside.
people.notFound((c) => c.html(message({
  heading: 'That page isn’t here', site: c.env.SITE_ORIGIN,
  text: 'The address may have a typo, or the page may be private or gone.',
  link: { href: `${c.env.SITE_ORIGIN}/`, text: 'Go to the demo it home page' },
}), 404));

people.onError((error, c) => {
  console.error(JSON.stringify({ event: 'error', host: 'my', message: error.message }));
  return c.html(message({ heading: 'Something went wrong', text: 'It’s our fault, not yours. Please try again in a minute.', site: c.env.SITE_ORIGIN }), 500);
});

people.get('/', (c) => c.redirect(c.env.SITE_ORIGIN));

// Find whose page it is, and send old usernames and capital letters to the right address.
const findProfile = async (c, next) => {
  const typed = c.req.param('username');
  const profile = await profileNamed(c.env, typed.toLowerCase());
  if (!profile) return c.notFound();
  const name = profile.movedTo ?? profile.username;
  if (name !== typed) {
    const { pathname } = new URL(c.req.url);
    return c.redirect(`/${name}/${pathname.split('/').slice(2).join('/')}`.replace(/\/$/, ''), 302);
  }
  c.set('profile', profile);
  await next();
};
people.use('/:username', findProfile);
people.use('/:username/*', async (c, next) => (c.get('profile') ? next() : findProfile(c, next)));

people.get('/:username', async (c) => {
  const profile = c.get('profile');
  if (!profile.is_public) return c.notFound();
  return c.html(profilePage({ profile, posts: await publicPostsBy(c.env, profile.user_id), env: c.env }));
});

for (const kind of ['avatar', 'header']) {
  people.get(`/:username/${kind}`, (c) => {
    const profile = c.get('profile');
    const key = profile[`${kind}_key`];
    return profile.is_public && key ? sendFile(c, key, 'webp', 'public, max-age=300') : c.notFound();
  });
}

const show = async (c, post, address, listed) => {
  if (!post) return c.notFound();
  if (!listed) c.header('X-Robots-Tag', 'noindex');
  return c.html(tutorialPage({ post, profile: c.get('profile'), address, listed, env: c.env }));
};

people.get('/:username/unlisted/:key', async (c) => {
  const { username, user_id } = c.get('profile');
  const post = await linkedPost(c.env, user_id, c.req.param('key'));
  // A post that's public now has a better address.
  if (post?.visibility === 'public') return c.redirect(`/${username}/${post.slug}`);
  return show(c, post, `${c.env.MY_ORIGIN}/${username}/unlisted/${c.req.param('key')}`, false);
});

people.get('/:username/unlisted/:key/files/:name', async (c) => {
  const post = await linkedPost(c.env, c.get('profile').user_id, c.req.param('key'));
  if (!post) return c.notFound();
  c.header('X-Robots-Tag', 'noindex');
  return sendPostFile(c, post, c.req.param('name'), 'private, max-age=300');
});

people.get('/:username/:slug', async (c) => {
  const { username, user_id } = c.get('profile');
  const post = await publicPost(c.env, user_id, c.req.param('slug'));
  return show(c, post, `${c.env.MY_ORIGIN}/${username}/${post?.slug}`, true);
});

people.get('/:username/:slug/files/:name', async (c) => {
  const post = await publicPost(c.env, c.get('profile').user_id, c.req.param('slug'));
  return post ? sendPostFile(c, post, c.req.param('name'), 'public, max-age=300') : c.notFound();
});

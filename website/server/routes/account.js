// The signed-in area: your posts, profile and settings. Every route here starts by checking who you are.

import { Hono } from 'hono';
import { deletePost, newLink, ownPost, postAddress, postsBy, savePost, sendFile, sendPostFile, storageUsed } from '../data/posts.js';
import { changeUsername, deleteAccount, isPicture, profileOf, removePicture, saveDefaultVisibility, savePicture, saveProfile } from '../data/profiles.js';
import { isOwner, waiting } from '../data/testers.js';
import { whoIs } from '../lib/auth.js';
import { line, lines, usernameProblem, VISIBILITIES, webAddress } from '../lib/check.js';
import { allow, HOUR, MINUTE } from '../lib/limits.js';
import { deleteAccountPage, deletePostPage, LINK_ROWS, postPage, postsPage, profilePage, settingsPage } from '../views/account.js';
import { message } from '../views/layout.js';
import { previewPage } from '../views/people.js';
import { goSignIn, signOut } from './sign-in.js';
import { testers } from './testers.js';

export const account = new Hono({ strict: false });

account.use(async (c, next) => {
  const me = await whoIs(c);
  if (!me) return goSignIn(c, '/account');
  if (!me.profile) return c.redirect('/account/welcome', 303);
  c.set('user', me.user);
  c.set('session', me.session);
  c.set('profile', { ...me.profile, links: JSON.parse(me.profile.links) });
  await next();
});

// After saving, the next page says what happened. Only these words can be shown.
const DONE = {
  post: 'Saved.', link: 'You have a new link. The old one no longer works.', deleted: 'Post deleted.',
  profile: 'Profile saved.', picture: 'Picture saved.', removed: 'Picture removed.',
  visibility: 'Saved. New posts will start this way.', username: 'Username changed.', device: 'Mac disconnected.',
};
const done = (c) => DONE[c.req.query('done')];

account.route('/testers', testers); // only for the owner

// MARK: - Posts

account.get('/', async (c) => {
  const { env } = c;
  const profile = c.get('profile');
  return c.html(postsPage({
    profile, posts: await postsBy(env, profile.user_id), done: done(c),
    testersWaiting: isOwner(env, c.get('user').email) ? await waiting(env) : null,
    address: (post) => (post ? !post.held && postAddress(env, profile, post) : `${env.MY_ORIGIN}/${profile.username}`),
  }));
});

const findPost = async (c, next) => {
  const post = await ownPost(c.env, c.get('user').id, c.req.param('id'));
  if (!post?.ready) return c.notFound();
  c.set('post', post);
  await next();
};
account.use('/posts/:id', findPost);
account.use('/posts/:id/*', async (c, next) => (c.get('post') ? next() : findPost(c, next)));

const showPost = (c, post, extra, status) => c.html(postPage({
  profile: c.get('profile'), post, address: postAddress(c.env, c.get('profile'), post), ...extra }), status);

account.get('/posts/:id', (c) => showPost(c, c.get('post'), { done: done(c) }));

account.post('/posts/:id', async (c) => {
  const post = c.get('post');
  const form = await c.req.parseBody();
  const title = line(form.title);
  const visibility = VISIBILITIES.includes(form.visibility) ? form.visibility : post.visibility;
  const content = {
    ...post.content,
    eyebrow: line(form.eyebrow).slice(0, 80),
    intro: lines(form.intro).slice(0, 2000),
    steps: post.content.steps.map((step, i) => ({
      ...step,
      title: line(form[`step-${i + 1}-title`]).slice(0, 200),
      instruction: lines(form[`step-${i + 1}-instruction`]).slice(0, 2000),
      alt: step.image ? line(form[`step-${i + 1}-alt`]).slice(0, 500) : step.alt,
    })),
  };
  const errors = {};
  if (!title || title.length > 120) errors.title = 'Enter a title, up to 120 characters.';
  content.steps.forEach((step, i) => { if (!step.title) errors[`step-${i + 1}-title`] = `Enter a title for step ${i + 1}.`; });
  if (!Object.keys(errors).length && !await savePost(c.env, post, { title, content, visibility, revision: Number(form.revision) })) {
    errors.form = 'This post was changed somewhere else, maybe from the app, while you were editing. Your changes are still here. Copy anything you want to keep, then open the post again.';
  }
  if (Object.keys(errors).length) return showPost(c, { ...post, title: title || post.title, content, visibility, revision: form.revision }, { errors }, 400);
  return c.redirect(`/account/posts/${post.id}?done=post`, 303);
});

account.get('/posts/:id/preview', (c) => c.html(previewPage({ post: c.get('post'), profile: c.get('profile') })));
account.get('/posts/:id/files/:name', (c) => sendPostFile(c, c.get('post'), c.req.param('name'), 'private, no-cache'));

account.post('/posts/:id/new-link', async (c) => {
  await newLink(c.env, c.get('post'));
  return c.redirect(`/account/posts/${c.get('post').id}?done=link`, 303);
});

account.get('/posts/:id/delete', (c) => c.html(deletePostPage({ profile: c.get('profile'), post: c.get('post') })));
account.post('/posts/:id/delete', async (c) => {
  await deletePost(c.env, c.get('post').id);
  return c.redirect('/account?done=deleted', 303);
});

// MARK: - Profile

const showProfile = (c, { values, errors, status } = {}) => {
  const profile = c.get('profile');
  return c.html(profilePage({
    profile, errors, done: done(c), address: `${c.env.MY_ORIGIN}/${profile.username}`,
    values: values ?? { displayName: profile.display_name, bio: profile.bio, links: profile.links, headerAlt: profile.header_alt, isPublic: profile.is_public },
  }), status);
};

account.get('/profile', (c) => showProfile(c));

account.post('/profile', async (c) => {
  const form = await c.req.parseBody();
  const values = { displayName: line(form.displayName), bio: lines(form.bio), headerAlt: line(form.headerAlt), isPublic: form.isPublic === 'yes',
    links: Array.from({ length: LINK_ROWS }, (_, i) => ({ label: line(form[`link-${i + 1}-label`]), url: line(form[`link-${i + 1}-url`]) })) };
  const errors = {};
  if (!values.displayName || values.displayName.length > 80) errors.displayName = 'Enter a name to show, up to 80 characters.';
  if (values.bio.length > 500) errors.bio = `Shorten “About you” to 500 characters. It’s ${values.bio.length} now.`;
  if (values.headerAlt.length > 300) errors.headerAlt = 'Shorten the description to 300 characters.';
  const links = [];
  values.links.forEach(({ label, url }, i) => {
    if (!label && !url) return;
    const safe = webAddress(url);
    if (!safe) errors[`link-${i + 1}-url`] = `Enter a web address for link ${i + 1}, like example.com/me.`;
    else if (label.length > 40) errors[`link-${i + 1}-label`] = `Shorten the name of link ${i + 1} to 40 characters.`;
    else links.push({ label: label || new URL(safe).hostname.replace(/^www\./, ''), url: safe });
  });
  if (Object.keys(errors).length) return showProfile(c, { values, errors, status: 400 });
  await saveProfile(c.env, c.get('user').id, { ...values, links });
  return c.redirect('/account/profile?done=profile', 303);
});

const PICTURE_LIMIT = 5_000_000;

account.use('/pictures/:kind/*', async (c, next) => (isPicture(c.req.param('kind')) ? next() : c.notFound()));

account.get('/pictures/:kind', (c) => {
  const key = isPicture(c.req.param('kind')) && c.get('profile')[`${c.req.param('kind')}_key`];
  return key ? sendFile(c, key, 'webp', 'private, no-cache') : c.notFound();
});

account.post('/pictures/:kind', async (c) => {
  const kind = c.req.param('kind');
  const again = (text, status) => showProfile(c, { errors: { [kind]: text }, status });
  const tooBig = 'Choose a picture smaller than 5 MB.';
  // Checked before reading, so a huge file is never loaded.
  if (!(Number(c.req.header('content-length')) <= PICTURE_LIMIT + 10_000)) return again(tooBig, 413);
  const file = (await c.req.parseBody())[kind];
  if (!(file instanceof File) || file.size === 0) return again('Choose a picture first.', 400);
  if (file.size > PICTURE_LIMIT) return again(tooBig, 413);
  if (!await allow(c.env, 'picture', c.get('user').id, 20, HOUR)) return again('That’s a lot of pictures. Please wait an hour.', 429);
  if (!await savePicture(c.env, c.get('profile'), kind, file)) return again('That file couldn’t be read as a picture. Try a JPEG or PNG.', 400);
  return c.redirect('/account/profile?done=picture', 303);
});

account.post('/pictures/:kind/remove', async (c) => {
  await removePicture(c.env, c.get('profile'), c.req.param('kind'));
  return c.redirect('/account/profile?done=removed', 303);
});

// MARK: - Settings

const showSettings = async (c, { errors, username, status } = {}) => {
  const { env } = c;
  const user = c.get('user');
  const { results: devices } = await env.DB.prepare('SELECT id, device, created_at, last_used_at FROM app_token WHERE user_id = ? ORDER BY created_at DESC').bind(user.id).all();
  return c.html(settingsPage({ user, profile: c.get('profile'), devices, errors, username, done: done(c), my: env.MY_ORIGIN,
    storage: { used: await storageUsed(env, user.id), limit: Number(env.STORAGE_PER_PERSON_MB) * 1e6 } }), status);
};

account.get('/settings', (c) => showSettings(c));

account.post('/settings/visibility', async (c) => {
  const { visibility } = await c.req.parseBody();
  if (VISIBILITIES.includes(visibility)) await saveDefaultVisibility(c.env, c.get('user').id, visibility);
  return c.redirect('/account/settings?done=visibility', 303);
});

account.post('/settings/username', async (c) => {
  const username = line((await c.req.parseBody()).username).toLowerCase();
  if (username === c.get('profile').username) return c.redirect('/account/settings', 303);
  const again = (text, status) => showSettings(c, { errors: { username: text }, username, status });
  const problem = usernameProblem(username);
  if (problem) return again(problem, 400);
  if (!await allow(c.env, 'username', c.get('user').id, 3, 24 * HOUR)) return again('You can change your username three times a day. Please try again tomorrow.', 429);
  if (!await changeUsername(c.env, c.get('profile'), username)) return again('That username isn’t available. Choose another.', 400);
  return c.redirect('/account/settings?done=username', 303);
});

account.post('/settings/devices/:id/remove', async (c) => {
  await c.env.DB.prepare('DELETE FROM app_token WHERE id = ? AND user_id = ?').bind(c.req.param('id'), c.get('user').id).run();
  return c.redirect('/account/settings?done=device', 303);
});

account.post('/sign-out-everywhere', async (c) => {
  const id = c.get('user').id;
  await signOut(c);
  await c.env.DB.batch(['session', 'app_token'].map((table) => c.env.DB.prepare(`DELETE FROM ${table} WHERE ${table === 'session' ? 'userId' : 'user_id'} = ?`).bind(id)));
  return c.redirect('/account/sign-in', 303);
});

// MARK: - Your data

account.get('/download', async (c) => {
  const user = c.get('user');
  const profile = await profileOf(c.env, user.id);
  const posts = await postsBy(c.env, user.id);
  const time = (ms) => ms && new Date(ms).toISOString();
  c.header('Content-Disposition', 'attachment; filename="demo-it-account.json"');
  return c.json({
    email: user.email, username: profile.username, displayName: profile.display_name, about: profile.bio, links: profile.links,
    headerDescription: profile.header_alt, profileIsOn: profile.is_public === 1, newPostsStartAs: profile.default_visibility,
    agreedToTerms: { version: profile.terms_version, at: time(profile.terms_agreed_at) }, accountMade: time(profile.created_at),
    posts: posts.map((post) => ({ title: post.title, visibility: post.visibility, address: postAddress(c.env, profile, post), published: time(post.published_at), lastChanged: time(post.updated_at), ...post.content })),
  });
});

// Deleting needs a sign-in from the last 15 minutes, in case someone else is at the keyboard.
const isFresh = (c) => Date.now() - new Date(c.get('session').createdAt).getTime() < 15 * MINUTE;

const showDelete = async (c, errors, status) => c.html(deleteAccountPage({
  profile: c.get('profile'), posts: (await postsBy(c.env, c.get('user').id)).length, fresh: isFresh(c), errors }), status);

account.get('/delete', (c) => showDelete(c));

account.post('/sign-in-again', async (c) => { await signOut(c); return goSignIn(c, '/account/delete'); });

account.post('/delete', async (c) => {
  if (!isFresh(c)) return showDelete(c, undefined, 403);
  if (line((await c.req.parseBody()).confirm).toLowerCase() !== c.get('profile').username) return showDelete(c, { confirm: `Type ${c.get('profile').username} to confirm.` }, 400);
  const id = c.get('user').id;
  await deleteAccount(c.env, id);
  await signOut(c);
  return c.html(message({ heading: 'Your account is deleted', text: 'Everything you published has been removed. Projects on your Mac are still there.', link: { href: '/', text: 'Go to the demo it home page' } }));
});

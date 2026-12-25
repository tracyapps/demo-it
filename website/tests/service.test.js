// npm test runs these. Each one is a promise the service makes to the people using it.

import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { after, before, test } from 'node:test';
import { start } from './service.js';

let service, ana, ben;
const jpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(200, 7)]);
const movie = Buffer.concat([Buffer.from([0, 0, 0, 24]), Buffer.from('ftypmp42'), Buffer.alloc(5000, 3)]);
const tutorial = {
  title: 'Reset your password', intro: 'Two quick steps.', language: 'en-US', languageName: 'English', durationMs: 18000, width: 1080, height: 1920,
  video: true, poster: true, captions: true,
  steps: [{ title: 'Open Settings', instruction: 'Press <Command> and comma.', alt: 'The Settings window', startMs: 0, image: true }, { title: 'Choose Reset', startMs: 5000 }],
  transcript: [{ title: 'Open Settings', text: 'First, open settings.' }],
};

before(async () => {
  service = await start(8811, { STORAGE_PER_PERSON_MB: '1', VIDEO_LIMIT_MB: '2', OWNER_EMAILS: 'ana@example.com' });
  ana = await service.person('ana@example.com', 'ana');
  ben = await service.person('ben@example.com', 'ben');
});
after(() => service?.stop());

/** Connects a Mac the way the app does, and returns something that calls the API with its key. */
async function connectMac(me) {
  const verifier = 'v'.repeat(50);
  const challenge = createHash('sha256').update(verifier).digest('base64url');
  const request = { challenge, state: 'state-1234', device: 'Studio Mac' };
  assert.match((await me.go(`/connect?${new URLSearchParams(request)}`)).text, /Studio Mac/);
  const answer = new URL((await me.go('/connect', { form: request })).headers.location);
  assert.equal(answer.protocol, 'demoit:');
  assert.equal(answer.searchParams.get('state'), 'state-1234');
  const code = answer.searchParams.get('code');
  const { token } = (await service.send(`${service.site}/api/v1/token`, { json: { code, verifier } })).json();
  const api = (path, options = {}) => service.send(`${service.site}/api/v1${path}`, { ...options, headers: { authorization: `Bearer ${token}`, ...options.headers } });
  return Object.assign(api, { code, verifier });
}

async function upload(api, id, video = movie) {
  for (const [name, body] of [['poster.jpg', jpeg], ['captions.vtt', 'WEBVTT\n'], ['step-1.jpg', jpeg]]) {
    assert.equal((await api(`/posts/${id}/files/${name}`, { method: 'PUT', body })).status, 204);
  }
  const { uploadId } = (await api(`/posts/${id}/video`, { json: { size: video.length } })).json();
  const part = (await api(`/posts/${id}/video/${uploadId}/1`, { method: 'PUT', body: video })).json();
  return api(`/posts/${id}/video/${uploadId}/finish`, { json: { parts: [part] } });
}

async function publish(api, more) {
  const post = (await api('/posts', { json: { ...tutorial, ...more } })).json();
  assert.equal((await upload(api, post.id)).status, 204);
  return (await api(`/posts/${post.id}/publish`, { method: 'POST' })).json();
}

test('the website itself still works, with its own rules', async () => {
  const home = await service.send(`${service.site}/`);
  assert.equal(home.status, 200);
  assert.match(home.text, /Hard to explain\?/);
  assert.match(home.headers['content-security-policy'], /form-action 'none'/);
  assert.equal((await service.send(`${service.site}/nope`)).status, 404);
});

test('the account area needs a sign-in', async () => {
  for (const path of ['/account', '/account/profile', '/account/settings', '/account/download', '/account/delete']) {
    const response = await service.send(service.site + path);
    assert.equal(response.status, 303, path);
    assert.equal(response.headers.location, '/account/sign-in');
  }
});

test('codes work once, wrong ones fail, and asking again too soon is refused', async () => {
  const me = service.browser();
  await me.go('/account/sign-in', { form: { email: 'once@example.com' } });
  const code = await service.lastCode('once@example.com');
  assert.equal((await me.go('/account/code', { form: { code: code === '000000' ? '111111' : '000000' } })).status, 400);
  assert.equal((await me.go('/account/sign-in', { form: { email: 'once@example.com' } })).status, 429);
  assert.equal((await me.go('/account/code', { form: { code: `${code.slice(0, 3)} ${code.slice(3)}` } })).status, 303);
  const other = service.browser();
  other.cookies.set('demoit-start', me.cookies.get('demoit-start') ?? encodeURIComponent('{"email":"once@example.com"}'));
  assert.equal((await other.go('/account/code', { form: { code } })).status, 400);
});

test('five wrong guesses use up a code', async () => {
  const me = service.browser();
  await me.go('/account/sign-in', { form: { email: 'guess@example.com' } });
  const code = await service.lastCode('guess@example.com');
  for (let i = 0; i < 5; i++) await me.go('/account/code', { form: { code: String((Number(code) + 1 + i) % 1e6).padStart(6, '0') } });
  assert.equal((await me.go('/account/code', { form: { code } })).status, 400);
});

test('forms sent from other websites are ignored', async () => {
  for (const origin of ['https://evil.example', service.my, 'null']) {
    assert.equal((await ana.go('/account/profile', { form: { displayName: 'Hacked' }, headers: { origin } })).status, 403, origin);
  }
});

test('no session details are kept beyond what sign-in needs, and codes are scrambled', () => {
  assert.deepEqual(service.sql('SELECT DISTINCT ipAddress, userAgent FROM session'), [{ ipAddress: '', userAgent: '' }]);
  assert.ok(service.sql('SELECT value FROM verification').every((row) => !/^\d{6}:/.test(row.value)));
});

test('usernames: reserved, taken and badly made ones are refused', async () => {
  for (const username of ['admin', 'ben', 'a', 'has space', '-dash', 'é-name']) {
    assert.equal((await ana.go('/account/settings/username', { form: { username } })).status, 400, username);
  }
});

test('a profile is hidden until it’s turned on, and what people type is shown as text', async () => {
  assert.equal((await service.send(`${service.my}/ben`)).status, 404);
  const form = { displayName: 'Ben <script>', bio: 'Hi & hello\nLine two', isPublic: 'yes', 'link-1-label': 'Site', 'link-1-url': 'example.com/me' };
  assert.equal((await ben.go('/account/profile', { form: { ...form, 'link-2-url': 'javascript:alert(1)' } })).status, 400);
  assert.equal((await ben.go('/account/profile', { form })).status, 303);
  const page = await service.send(`${service.my}/ben`);
  assert.equal(page.status, 200);
  assert.match(page.text, /Ben &lt;script&gt;/);
  assert.match(page.text, /Hi &amp; hello<br>Line two/);
  assert.match(page.text, /href="https:\/\/example\.com\/me"/);
  assert.doesNotMatch(page.text, /ben@example\.com/);
  assert.match(page.headers['content-security-policy'], /default-src 'none'.*form-action 'none'/);
  assert.equal((await service.send(`${service.my}/BEN`)).headers.location, '/ben');
});

test('old usernames lead to the new one, and nobody else can take them', async () => {
  const cat = await service.person('cat@example.com', 'cat-one');
  await cat.go('/account/profile', { form: { displayName: 'Cat', isPublic: 'yes' } });
  assert.equal((await cat.go('/account/settings/username', { form: { username: 'cat-two' } })).status, 303);
  assert.equal((await service.send(`${service.my}/cat-one/some-post`)).headers.location, '/cat-two/some-post');
  assert.equal((await ana.go('/account/settings/username', { form: { username: 'cat-one' } })).status, 400);
  assert.equal((await cat.go('/account/settings/username', { form: { username: 'cat-one' } })).status, 303);
  assert.equal((await service.send(`${service.my}/cat-one`)).status, 200);
});

test('pictures are cropped and saved again as WebP; other files are refused', async () => {
  const send = (kind, bytes, type) => {
    const body = Buffer.concat([Buffer.from(`--x\r\nContent-Disposition: form-data; name="${kind}"; filename="a"\r\nContent-Type: ${type}\r\n\r\n`), bytes, Buffer.from('\r\n--x--\r\n')]);
    return ben.go(`/account/pictures/${kind}`, { body, headers: { 'content-type': 'multipart/form-data; boundary=x', origin: service.site } });
  };
  assert.equal((await send('avatar', readFileSync('public/images/icon-180.png'), 'image/png')).status, 303);
  const picture = await service.send(`${service.my}/ben/avatar`);
  assert.equal(picture.headers['content-type'], 'image/webp');
  assert.equal(picture.bytes.toString('latin1', 8, 12), 'WEBP');
  assert.equal((await send('avatar', Buffer.from('<svg xmlns="http://www.w3.org/2000/svg"/>'), 'image/png')).status, 400);
  assert.equal((await send('avatar', Buffer.alloc(5_100_000), 'image/png')).status, 413);
  assert.equal((await ben.go('/account/pictures/avatar/remove', { form: {} })).status, 303);
  assert.equal((await service.send(`${service.my}/ben/avatar`)).status, 404);
});

test('the app connects once per code, and only with the right verifier', async () => {
  const api = await connectMac(ana);
  assert.equal((await api('/me')).json().username, 'ana');
  assert.equal((await service.send(`${service.site}/api/v1/token`, { json: { code: api.code, verifier: api.verifier } })).status, 400);
  assert.equal((await service.send(`${service.site}/api/v1/me`)).status, 401);
  const request = { challenge: 'c'.repeat(43), state: 'state-1234', device: 'X' };
  const code = new URL((await ana.go('/connect', { form: request })).headers.location).searchParams.get('code');
  assert.equal((await service.send(`${service.site}/api/v1/token`, { json: { code, verifier: 'w'.repeat(50) } })).status, 400);
});

test('new posts are private unless the default or the app says otherwise', async () => {
  const api = await connectMac(ana);
  const post = await publish(api);
  assert.equal(post.visibility, 'private');
  assert.equal(post.url, null);
  assert.equal((await service.send(`${service.my}/ana/reset-your-password`)).status, 404);
  assert.equal((await service.send(`${service.my}/ana/reset-your-password/files/video.mp4`)).status, 404);
  assert.match((await ana.go(`/account/posts/${post.id}/preview`)).text, /Press &lt;Command&gt; and comma\./);
  assert.equal((await ana.go(`/account/posts/${post.id}/files/video.mp4`)).status, 200);

  await ana.go('/account/settings/visibility', { form: { visibility: 'unlisted' } });
  const next = await publish(api);
  assert.equal(next.visibility, 'unlisted');
  await api(`/posts/${next.id}`, { method: 'DELETE' });
  await api(`/posts/${post.id}`, { method: 'DELETE' });
});

test('unlisted needs the link; public is on the profile; each change takes effect at once', async () => {
  const api = await connectMac(ana);
  await ana.go('/account/profile', { form: { displayName: 'Ana', isPublic: 'yes' } });
  const post = await publish(api, { visibility: 'unlisted' });
  assert.match(post.url, /\/ana\/unlisted\/[a-z2-9]{16}$/);
  const page = await service.send(post.url);
  assert.equal(page.status, 200);
  assert.equal(page.headers['x-robots-tag'], 'noindex');
  assert.equal((await service.send(`${service.my}/ana/reset-your-password`)).status, 404);
  assert.doesNotMatch((await service.send(`${service.my}/ana`)).text, /Reset your password/);

  await ana.go(`/account/posts/${post.id}/new-link`, { form: {} });
  assert.equal((await service.send(post.url)).status, 404);
  assert.equal((await service.send(`${post.url}/files/poster.jpg`)).status, 404);
  const { url, revision } = (await api(`/posts/${post.id}`)).json();

  const words = { revision, visibility: 'public', title: 'Change your password', intro: '', 'step-1-title': 'Open it', 'step-1-instruction': 'Do', 'step-1-alt': 'A window', 'step-2-title': 'Two' };
  assert.equal((await ana.go(`/account/posts/${post.id}`, { form: words })).status, 303);
  assert.equal((await service.send(url)).headers.location, '/ana/reset-your-password'); // the address outlives a new title
  assert.match((await service.send(`${service.my}/ana/reset-your-password`)).text, /<h1>Change your password<\/h1>/);
  assert.match((await service.send(`${service.my}/ana`)).text, /Change your password/);

  // A second tab, or the app, with an older copy can't overwrite that.
  assert.equal((await ana.go(`/account/posts/${post.id}`, { form: words })).status, 400);
  assert.equal((await api(`/posts/${post.id}`, { method: 'PUT', json: { ...tutorial, revision } })).json().error.code, 'changed_elsewhere');

  service.sql(`UPDATE post SET held = 1 WHERE id = '${post.id}'`);
  assert.equal((await service.send(`${service.my}/ana/reset-your-password`)).status, 404);
  assert.equal((await service.send(`${service.my}/ana/reset-your-password/files/video.mp4`)).status, 404);
  await api(`/posts/${post.id}`, { method: 'DELETE' });
});

test('players can ask for part of a video', async () => {
  const post = await publish(await connectMac(ana), { visibility: 'public' });
  const video = `${post.url}/files/video.mp4`;
  const part = await service.send(video, { headers: { range: 'bytes=4-7' } });
  assert.equal(part.status, 206);
  assert.equal(part.text, 'ftyp');
  assert.equal(part.headers['content-range'], `bytes 4-7/${movie.length}`);
  const end = await service.send(video, { headers: { range: 'bytes=-10' } });
  assert.equal(end.status, 206);
  assert.equal(end.headers['content-range'], `bytes ${movie.length - 10}-${movie.length - 1}/${movie.length}`);
  assert.equal((await service.send(video, { headers: { range: 'bytes=0-' } })).bytes.length, movie.length);
  const whole = await service.send(video);
  assert.equal(whole.headers['content-type'], 'video/mp4');
  assert.equal((await service.send(video, { headers: { 'if-none-match': whole.headers.etag } })).status, 304);
  assert.equal((await service.send(video, { headers: { range: 'bytes=999999-' } })).status, 416);
});

test('nobody can reach someone else’s posts', async () => {
  const post = await publish(await connectMac(ana));
  const bens = await connectMac(ben);
  for (const [method, path] of [['GET', ''], ['DELETE', ''], ['POST', '/publish'], ['PUT', '/files/poster.jpg']]) {
    assert.equal((await bens(`/posts/${post.id}${path}`, { method, body: method === 'PUT' ? jpeg : undefined })).status, 404, method + path);
  }
  for (const path of ['', '/preview', '/files/video.mp4', '/delete']) assert.equal((await ben.go(`/account/posts/${post.id}${path}`)).status, 404, path);
  assert.equal((await ben.go(`/account/posts/${post.id}/delete`, { form: {} })).status, 404);
});

test('uploads: wrong kinds, missing files and full accounts are refused', async () => {
  const api = await connectMac(ben);
  const { id, missing } = (await api('/posts', { json: tutorial })).json();
  assert.deepEqual(missing, ['video.mp4', 'poster.jpg', 'captions.vtt', 'step-1.jpg']);
  assert.equal((await api(`/posts/${id}/publish`, { method: 'POST' })).json().error.code, 'files_missing');
  assert.equal((await api(`/posts/${id}/files/poster.jpg`, { method: 'PUT', body: '<html>' })).status, 415);
  assert.equal((await api(`/posts/${id}/files/index.html`, { method: 'PUT', body: '<html>' })).status, 404);
  assert.equal((await upload(api, id, Buffer.alloc(500))).status, 415);
  assert.equal((await api(`/posts/${id}/video`, { json: { size: 1_500_000 } })).json().error.code, 'storage_full');
  assert.equal((await api(`/posts/${id}/video`, { json: { size: 3_000_000 } })).json().error.code, 'file_too_big');
  assert.equal((await api('/posts', { json: { title: '' } })).status, 400);
});

test('reports are saved, and need a real page', async () => {
  const form = { page: `${service.my}/ana`, reason: 'scam', details: 'Look', email: '' };
  assert.equal((await service.send(`${service.site}/report`, { form: { ...form, page: 'https://evil.example/' } })).status, 400);
  assert.match((await service.send(`${service.site}/report`, { form })).text, /Report sent/);
  assert.equal(service.sql('SELECT count(*) AS n FROM report')[0].n, 1);
});

test('links after sign-in can’t lead to another site', async () => {
  const me = service.browser();
  me.cookies.set('demoit-start', encodeURIComponent('{"email":"next@example.com","next":"https://evil.example"}'));
  await me.go('/account/sign-in', { form: { email: 'next@example.com' } });
  await me.go('/account/code', { form: { code: await service.lastCode('next@example.com') } });
  assert.equal((await me.go('/account/welcome', { form: { displayName: 'N', username: 'next-one', terms: 'yes' } })).headers.location, '/account');
});

test('asking to test: people are saved once, robots go to spam, and everyone sees the same answer', async () => {
  const visitor = service.browser();
  const opened = async () => /name="opened" value="([^"]+)"/.exec((await visitor.go('/testing')).text)[1];
  const ask = (form) => visitor.go('/testing', { form: { about: '', website: '', ...form } });
  const status = (email) => service.sql(`SELECT status FROM tester WHERE email = '${email}'`)[0]?.status;

  const early = await opened();
  assert.match((await ask({ email: 'not an address', opened: early })).text, /Enter an email address like/);
  const fast = await ask({ email: 'fast@example.com', opened: early });
  assert.equal(status('fast@example.com'), 'spam');
  await new Promise((done) => setTimeout(done, 2100));

  const answer = await ask({ email: 'Kim@Example.com', about: 'How to use our library catalog', opened: early });
  assert.equal(answer.status, 200);
  assert.equal(answer.text, fast.text);
  assert.equal(status('kim@example.com'), 'interested');

  await ask({ email: 'trap@example.com', opened: early, website: 'https://example.com' });
  assert.equal(status('trap@example.com'), 'spam');
  await ask({ email: 'forged@example.com', opened: `${Date.now() - 60_000}.abc` });
  assert.equal(status('forged@example.com'), 'spam');
  await ask({ email: 'fast@example.com', opened: early }); // a real person who was only quick the first time
  assert.equal(status('fast@example.com'), 'interested');

  assert.equal((await ask({ email: 'more@example.com', opened: early })).status, 429); // five an hour from one place
  assert.equal(status('more@example.com'), undefined);
});

test('only the owner can open the Testers page', async () => {
  for (const path of ['/account/testers', '/account/testers/invite', '/account/testers/remove', '/account/testers/clear-spam', '/account/testers/not-spam']) {
    assert.equal((await ben.go(path, path.endsWith('testers') ? {} : { form: { email: 'kim@example.com' } })).status, 404, path);
    assert.equal((await service.browser().go(path)).status, 303, path);
  }
  assert.doesNotMatch((await ben.go('/account')).text, /Invite testers/);
  assert.equal(service.sql(`SELECT status FROM tester WHERE email = 'kim@example.com'`)[0].status, 'interested');
  assert.match((await ana.go('/account')).text, /Invite testers/);
  assert.match((await ana.go('/account/testers')).text, /How to use our library catalog/);
});

test('the daily clean-up removes what has expired and keeps the rest', async () => {
  await service.person('unfinished@example.com');
  const old = Date.now() - 8 * 86_400_000;
  service.sql(`UPDATE user SET createdAt = '${new Date(old).toISOString()}'`);
  service.sql(`UPDATE post SET ready = 0, updated_at = ${old} WHERE id = (SELECT id FROM post WHERE ready = 0 LIMIT 1)`);
  for (const [email, status, days] of [['old-spam', 'spam', 31], ['new-spam', 'spam', 29], ['old-ask', 'interested', 366], ['new-ask', 'interested', 0]]) {
    const time = Date.now() - days * 86_400_000;
    service.sql(`INSERT INTO tester (email, status, created_at, updated_at) VALUES ('${email}@example.com', '${status}', ${time}, ${time})`);
  }
  const before = service.sql('SELECT count(*) AS n FROM post')[0].n;
  await service.send(`${service.site}/cdn-cgi/handler/scheduled`);
  for (let i = 0; i < 20 && !service.log().includes('cleaned_up'); i++) await new Promise((done) => setTimeout(done, 100));
  assert.equal(service.sql(`SELECT count(*) AS n FROM user WHERE email = 'unfinished@example.com'`)[0].n, 0);
  assert.equal(service.sql(`SELECT count(*) AS n FROM user WHERE email = 'ana@example.com'`)[0].n, 1);
  assert.deepEqual(service.sql(`SELECT email FROM tester WHERE email LIKE '%-spam@%' OR email LIKE '%-ask@%' ORDER BY email`).map((t) => t.email), ['new-ask@example.com', 'new-spam@example.com']);
  for (let i = 0; i < 20 && !service.log().includes('Email to ana@example.com: 3 new people'); i++) await new Promise((done) => setTimeout(done, 100));
  assert.match(service.log(), /Email to ana@example.com: 3 new people want to test demo it/);
  assert.equal(service.sql('SELECT count(*) AS n FROM post')[0].n, before - 1);
});

test('signing out everywhere disconnects Macs too', async () => {
  const api = await connectMac(ben);
  await ben.go('/account/sign-out-everywhere', { form: {} });
  assert.equal((await api('/me')).status, 401);
  assert.equal((await ben.go('/account')).status, 303);
});

test('deleting an account removes everything, and needs a recent sign-in', async () => {
  const dee = await service.person('dee@example.com', 'dee');
  const post = await publish(await connectMac(dee), { visibility: 'public' });
  service.sql(`UPDATE session SET createdAt = '2026-01-01T00:00:00.000Z' WHERE userId = (SELECT id FROM user WHERE email = 'dee@example.com')`);
  assert.equal((await dee.go('/account/delete', { form: { confirm: 'dee' } })).status, 403);
  service.sql(`UPDATE session SET createdAt = '${new Date().toISOString()}' WHERE userId = (SELECT id FROM user WHERE email = 'dee@example.com')`);
  assert.equal((await dee.go('/account/delete', { form: { confirm: 'no' } })).status, 400);
  assert.equal((await dee.go('/account/delete', { form: { confirm: 'dee' } })).status, 200);
  assert.equal((await service.send(post.url)).status, 404);
  assert.equal(service.sql(`SELECT (SELECT count(*) FROM user WHERE email = 'dee@example.com') + (SELECT count(*) FROM profile WHERE username = 'dee')
    + (SELECT count(*) FROM post WHERE id = '${post.id}') + (SELECT count(*) FROM post_file WHERE post_id = '${post.id}') AS n`)[0].n, 0);
});

test('while accounts are by invitation, others get no code and can’t tell', async () => {
  const closed = await start(8812, { SIGNUPS: 'invite', INVITED_EMAILS: 'Friend@example.com, two@example.com', OWNER_EMAILS: 'friend@example.com' });
  try {
    const stranger = closed.browser();
    assert.equal((await stranger.go('/account/sign-in', { form: { email: 'stranger@example.com' } })).headers.location, '/account/code');
    const owner = await closed.person('friend@example.com', 'friend');
    assert.doesNotMatch(closed.log(), /Email to stranger/);
    assert.equal((await stranger.go('/account/code', { form: { code: '123456' } })).status, 400);
    assert.deepEqual(closed.sql('SELECT email FROM user'), [{ email: 'friend@example.com' }]);

    // Inviting from the Testers page sends one email, lets them in, and can be taken back.
    const invite = () => owner.go('/account/testers/invite', { form: { email: 'New@example.com', note: 'Download: https://example.com/app', send: 'yes' } });
    assert.match((await invite()).headers.location, /done=sent/);
    assert.match((await invite()).headers.location, /done=already/);
    assert.equal(closed.log().match(/Email to new@example.com: You’re invited/g).length, 1);
    assert.match(closed.log(), /Download: https:\/\/example.com\/app/);
    await owner.go('/account/testers/remove', { form: { email: 'new@example.com' } });
    await closed.browser().go('/account/sign-in', { form: { email: 'new@example.com' } });
    assert.doesNotMatch(closed.log(), /Email to new@example.com: \d/);
    await owner.go('/account/testers/invite', { form: { email: 'new2@example.com' } });
    assert.doesNotMatch(closed.log(), /Email to new2@example.com/); // the box was off
    await closed.person('new2@example.com', 'newbie');
    assert.match((await owner.go('/account/testers')).text, /Has an account/);
  } finally { await closed.stop(); }
});

test('before the secrets are added, the site works and says accounts aren’t open', async () => {
  const early = await start(8813, { AUTH_SECRET: '' });
  try {
    const get = async (path) => (await early.send(early.site + path)).status;
    assert.deepEqual([await get('/'), await get('/privacy'), await get('/account/sign-in'), await get('/api/v1/me')], [200, 200, 503, 503]);
    const { error } = (await early.send(`${early.site}/api/v1/me`)).json();
    assert.deepEqual([error.missing, error.unknown], [['AUTH_SECRET', 'RESEND_API_KEY', 'INVITED_EMAILS'], 0]);
  } finally { await early.stop(); }
});

// The signed-in pages: your posts, one post, your profile and settings.

import { clock, count, day, duration, errorList, field, html, megabytes, page, saved, short, titled, visibilityChoice, visibilityName } from './layout.js';

const plural = (post) => [post.content.video && duration(post.content.durationMs), post.content.steps.length && count(post.content.steps.length, 'step')].filter(Boolean).join(', ');

/** A link that's easy to copy: select the field, then copy. */
const copyable = ({ label, address }) => html`<div class="field">
  <label for="address">${label}</label>
  <input id="address" type="text" readonly value="${address}">
</div>`;

const held = html`<p class="notice notice--error">This is hidden from everyone but you, because it was reported and is being looked at.</p>`;

// MARK: - Your posts

export const postsPage = ({ profile, posts, address, done, testersWaiting = null }) => page({
  title: titled('Your posts', { done }), account: profile.username, current: '/account',
  body: html`<section class="section"><div class="wrap wrap--form stack">
    <h1>Your posts</h1>
    ${saved(done)}
    ${posts.length === 0 ? html`
      <p>Nothing here yet. Videos and tutorials you publish from demo it on your Mac show up here.</p>`
    : html`<ul class="posts" role="list">${posts.map((post) => html`<li class="post-row">
        <div>
          <h2><a href="/account/posts/${post.id}">${post.title}</a></h2>
          <p>${[plural(post), post.published_at && html`Published ${day(post.published_at)}`].filter(Boolean).map((part, i) => html`${i > 0 && ' · '}${part}`)}</p>
          ${post.held === 1 && html`<p><strong>Hidden while a report is looked at</strong></p>`}
        </div>
        <p class="badge badge--${post.visibility}">${visibilityName(post.visibility)}</p>
        <p>${address(post) ? html`<a href="${address(post)}">View<span class="hidden"> ${post.title}</span></a>`
          : html`<a href="/account/posts/${post.id}/preview">Preview<span class="hidden"> ${post.title}</span></a>`}</p>
      </li>`)}</ul>`}
    <h2>Your profile</h2>
    ${profile.is_public ? html`<p>Your profile is on. <a href="${address(null)}">View your profile</a></p>`
      : html`<p>Your profile is off, so nobody can see it. <a href="/account/profile">Set up your profile</a></p>`}
    ${testersWaiting !== null && html`<h2>Testers</h2>
      <p>${testersWaiting === 0 ? 'Nobody is waiting for an invitation.' : `${count(testersWaiting, 'person is', 'people are')} waiting for an invitation.`} <a href="/account/testers">Invite testers</a></p>`}
  </div></section>`,
});

// MARK: - One post

export const postPage = ({ profile, post, address, errors, done }) => page({
  title: titled(post.title, { errors, done }), account: profile.username,
  body: html`<section class="section"><div class="wrap wrap--form stack">
    <p><a href="/account">Your posts</a></p>
    <h1>${post.title}</h1>
    ${saved(done)}
    ${errorList(errors)}
    ${post.held === 1 && held}
    ${address ? copyable({ label: 'Link to share', address }) : html`<p>This is private, so there’s no link to share. Choose Unlisted or Public below to get one.</p>`}
    <p>${address ? html`<a href="${address}">Open the page</a>` : html`<a href="/account/posts/${post.id}/preview">Preview the page</a>`}</p>

    <form method="post" action="/account/posts/${post.id}" class="form">
      <input type="hidden" name="revision" value="${post.revision}">
      ${visibilityChoice({ legend: 'Who can see this', value: post.visibility })}
      ${field({ name: 'title', label: 'Title', value: post.title, errors, attributes: html`required maxlength="120"` })}
      ${field({ name: 'eyebrow', label: 'Small heading above the title (optional)', value: post.content.eyebrow, errors, attributes: html`maxlength="80"` })}
      ${field({ name: 'intro', label: 'Introduction (optional)', value: post.content.intro, errors, rows: 4, attributes: html`maxlength="2000"` })}
      ${post.content.steps.length > 0 && html`<h2>Steps</h2>
        <p>To change the video, the pictures or the order of the steps, edit the project in demo it and publish it again.</p>`}
      ${post.content.steps.map((step, i) => html`<fieldset class="step-edit">
        <legend>Step ${i + 1}, at ${clock(step.startMs)}</legend>
        ${step.image && html`<img src="/account/posts/${post.id}/files/step-${i + 1}.jpg" width="${post.content.width}" height="${post.content.height}" alt="${step.alt || `Step ${i + 1}, not described yet`}" loading="lazy">`}
        <div class="stack">
          ${field({ name: `step-${i + 1}-title`, label: 'Title', value: step.title, errors, attributes: html`required maxlength="200"` })}
          ${field({ name: `step-${i + 1}-instruction`, label: 'What to do', value: step.instruction, errors, rows: 3, attributes: html`maxlength="2000"` })}
          ${step.image && field({ name: `step-${i + 1}-alt`, label: 'Picture description', hint: 'Read aloud to people who can’t see the picture.', value: step.alt, errors, rows: 2, attributes: html`maxlength="500"` })}
        </div>
      </fieldset>`)}
      <button class="button">Save changes</button>
    </form>

    ${post.visibility === 'unlisted' && html`<h2>Make a new link</h2>
      <p>The link above stops working at once, and you get a different one to share.</p>
      <form method="post" action="/account/posts/${post.id}/new-link"><button class="button button--quiet">Make a new link</button></form>`}
    <h2>Delete this post</h2>
    <p>This removes the page, its video and its pictures from the web. Your project on your Mac isn’t touched.</p>
    <p><a href="/account/posts/${post.id}/delete">Delete this post</a></p>
  </div></section>`,
});

export const deletePostPage = ({ profile, post }) => page({
  title: titled(`Delete ${post.title}?`), account: profile.username,
  body: html`<section class="section"><div class="wrap wrap--form stack">
    <h1>Delete “${post.title}”?</h1>
    <p>The page, its video and its pictures are removed from the web for good. Links to it stop working. Your project on your Mac isn’t touched.</p>
    <form method="post" action="/account/posts/${post.id}/delete" class="actions">
      <button class="button button--danger">Delete it</button>
      <a href="/account/posts/${post.id}">Keep it</a>
    </form>
  </div></section>`,
});

// MARK: - Profile

export const LINK_ROWS = 6;

const picture = ({ kind, name, about, has }) => html`<section class="picture-edit" aria-labelledby="${kind}-title">
  <h3 id="${kind}-title">${name}</h3>
  ${has && html`<img class="picture-edit__${kind}" src="/account/pictures/${kind}" alt="Your current ${name.toLowerCase()}">`}
  <form method="post" action="/account/pictures/${kind}" enctype="multipart/form-data" class="form">
    ${field({ name: kind, label: has ? `Choose a different ${name.toLowerCase()}` : `Choose a ${name.toLowerCase()}`, hint: about, type: 'file',
      attributes: html`required accept="image/jpeg,image/png,image/webp,image/heic,image/avif"` })}
    <button class="button button--quiet">Upload ${name.toLowerCase()}</button>
  </form>
  ${has && html`<form method="post" action="/account/pictures/${kind}/remove"><button class="link-button">Remove ${name.toLowerCase()}</button></form>`}
</section>`;

export const profilePage = ({ profile, values, address, errors, done }) => page({
  title: titled('Profile', { errors, done }), account: profile.username, current: '/account/profile',
  body: html`<section class="section"><div class="wrap wrap--form stack">
    <h1>Profile</h1>
    ${saved(done)}
    ${errorList(errors)}
    ${profile.held === 1 && held}
    ${profile.is_public ? html`<p>Your profile is on. <a href="${address}">View it at ${short(address)}</a></p>`
      : html`<p>Your profile is off. Fill it in, then turn it on below. Its address will be <strong>${short(address)}</strong>.</p>`}

    <form method="post" action="/account/profile" class="form">
      <div class="choice">
        <input type="checkbox" id="isPublic" name="isPublic" value="yes" aria-describedby="isPublic-hint" ${values.isPublic && 'checked'}>
        <label for="isPublic">Show my profile to everyone</label>
        <p class="field__hint" id="isPublic-hint">It lists your public posts. Public and unlisted posts keep their own pages even when this is off.</p>
      </div>
      ${field({ name: 'displayName', label: 'Name to show', value: values.displayName, errors, attributes: html`required maxlength="80" autocomplete="name"` })}
      ${field({ name: 'bio', label: 'About you (optional)', hint: 'Up to 500 characters.', value: values.bio, errors, rows: 4, attributes: html`maxlength="500"` })}
      <fieldset class="link-rows">
        <legend>Links (optional)</legend>
        <p class="field__hint">Your website and social pages. Leave a name empty to show the site’s address.</p>
        ${Array.from({ length: LINK_ROWS }, (_, i) => html`<div class="link-row" role="group" aria-label="Link ${i + 1}">
          ${field({ name: `link-${i + 1}-label`, label: 'Name', value: values.links[i]?.label, errors, attributes: html`maxlength="40"` })}
          ${field({ name: `link-${i + 1}-url`, label: 'Web address', value: values.links[i]?.url, errors, attributes: html`maxlength="300" inputmode="url" autocapitalize="none" autocorrect="off" spellcheck="false"` })}
        </div>`)}
      </fieldset>
      ${field({ name: 'headerAlt', label: 'Header image description (optional)', hint: 'Read aloud to people who can’t see it. Leave this empty if the image is only decoration.', value: values.headerAlt, errors, attributes: html`maxlength="300"` })}
      <button class="button">Save profile</button>
    </form>

    <h2>Pictures</h2>
    <p>JPEG, PNG, WebP, HEIC or AVIF, up to 5 MB. Pictures are cropped to fit, and hidden details such as where a photo was taken are removed.</p>
    ${picture({ kind: 'avatar', name: 'Profile image', about: 'Square works best.', has: profile.avatar_key })}
    ${picture({ kind: 'header', name: 'Header image', about: 'Wide works best, about four times as wide as it is tall.', has: profile.header_key })}
  </div></section>`,
});

// MARK: - Settings

export const settingsPage = ({ user, profile, devices, storage, my, errors, done, username }) => page({
  title: titled('Settings', { errors, done }), account: profile.username, current: '/account/settings',
  body: html`<section class="section"><div class="wrap wrap--form stack">
    <h1>Settings</h1>
    ${saved(done)}
    ${errorList(errors)}

    <h2>New posts</h2>
    <form method="post" action="/account/settings/visibility" class="form">
      ${visibilityChoice({ legend: 'Start new posts as', value: profile.default_visibility })}
      <p>You can still choose something else for each post.</p>
      <button class="button">Save</button>
    </form>

    <h2>Username</h2>
    <form method="post" action="/account/settings/username" class="form">
      ${field({ name: 'username', label: 'Username', hint: `Your address is ${short(my)}/${profile.username}. If you change it, old links lead to the new address.`, value: username ?? profile.username, errors,
        attributes: html`required minlength="3" maxlength="30" autocomplete="username" autocapitalize="none" autocorrect="off" spellcheck="false"` })}
      <button class="button">Change username</button>
    </form>

    <h2>Signed in</h2>
    <p>You’re signed in as <strong>${user.email}</strong>.</p>
    ${devices.length > 0 && html`<ul class="posts" role="list">${devices.map((device) => html`<li class="post-row">
      <div><h3>${device.device}</h3><p>Connected ${day(device.created_at)}, last used ${day(device.last_used_at)}</p></div>
      <form method="post" action="/account/settings/devices/${device.id}/remove"><button class="link-button">Disconnect<span class="hidden"> ${device.device}</span></button></form>
    </li>`)}</ul>`}
    <form method="post" action="/account/sign-out-everywhere"><button class="button button--quiet">Sign out everywhere</button></form>
    <p>This signs out every browser and disconnects every Mac.</p>

    <h2>Storage</h2>
    <p><label for="storage">${megabytes(storage.used)} of ${megabytes(storage.limit)} used</label></p>
    <meter id="storage" min="0" max="${storage.limit}" high="${storage.limit * 0.9}" value="${storage.used}"></meter>

    <h2>Your data</h2>
    <p><a href="/account/download">Download your account details</a> as a file. It has your profile and the words of your posts. Your videos are in demo it on your Mac, or on each post’s page.</p>
    <p><a href="/account/delete">Delete your account</a></p>
  </div></section>`,
});

export const deleteAccountPage = ({ profile, posts, fresh, errors }) => page({
  title: titled('Delete your account', { errors }), account: profile.username,
  body: html`<section class="section"><div class="wrap wrap--form stack">
    <h1>Delete your account</h1>
    ${errorList(errors)}
    <p>This removes your profile, ${count(posts, 'post')}, every video and picture you uploaded, and your email address. It can’t be undone. Projects on your Mac aren’t touched.</p>
    <p>Your username, <strong>${profile.username}</strong>, becomes free for someone else to use.</p>
    ${fresh ? html`<form method="post" action="/account/delete" class="form">
      ${field({ name: 'confirm', label: `Type ${profile.username} to confirm`, errors, attributes: html`required autocomplete="off" autocapitalize="none" autocorrect="off" spellcheck="false"` })}
      <div class="actions"><button class="button button--danger">Delete my account</button> <a href="/account/settings">Keep my account</a></div>
    </form>` : html`<p>To be sure it’s you, sign in again first. We’ll bring you back here.</p>
    <form method="post" action="/account/sign-in-again" class="actions"><button class="button">Sign in again</button> <a href="/account/settings">Keep my account</a></form>`}
  </div></section>`,
});

// MARK: - Connecting the app

export const connectPage = ({ profile, user, request }) => page({
  title: titled('Connect demo it'), account: profile.username,
  body: html`<section class="section"><div class="wrap wrap--form stack">
    <h1>Connect demo it on this Mac?</h1>
    <p><strong>${request.device}</strong> is asking to use your account, <strong>${profile.username}</strong> (${user.email}).</p>
    <p>It will be able to publish, change and delete your posts. It can’t change your profile or delete your account. You can disconnect it at any time in Settings.</p>
    <p>Only continue if you just chose this in the demo it app.</p>
    <form method="post" action="/connect" class="actions">
      <input type="hidden" name="challenge" value="${request.challenge}">
      <input type="hidden" name="state" value="${request.state}">
      <input type="hidden" name="device" value="${request.device}">
      <button class="button">Connect</button>
      <a href="/account">Don’t connect</a>
    </form>
  </div></section>`,
});

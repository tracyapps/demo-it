// The pages on my.demoit.app: a profile, and a tutorial. Tutorials are also shown as a preview in the account.

import { clock, count, day, duration, html, page } from './layout.js';

/** Typed line breaks become line breaks. */
const prose = (text) => text.split('\n').map((part, i) => html`${i > 0 && html`<br>`}${part}`);

// MARK: - Profile

export const profilePage = ({ profile, posts, env }) => {
  const home = `/${profile.username}`;
  const about = profile.bio.replace(/\s+/g, ' ').slice(0, 160) || `Videos and tutorials by ${profile.display_name}.`;
  return page({
    title: `${profile.display_name} (${profile.username}): demo it`, description: about, site: env.SITE_ORIGIN,
    head: html`<link rel="canonical" href="${env.MY_ORIGIN}${home}">
  <meta property="og:type" content="profile">
  <meta property="og:title" content="${profile.display_name}">
  <meta property="og:description" content="${about}">
  <meta property="og:url" content="${env.MY_ORIGIN}${home}">
  ${profile.avatar_key && html`<meta property="og:image" content="${env.MY_ORIGIN}${home}/avatar">`}`,
    body: html`
    <div class="profile-header">${profile.header_key && html`<img src="${home}/header" width="1600" height="400" alt="${profile.header_alt}">`}</div>
    <section class="wrap profile">
      ${profile.avatar_key ? html`<img class="profile__avatar" src="${home}/avatar" width="400" height="400" alt="">`
        : html`<span class="profile__avatar" aria-hidden="true">${[...profile.display_name][0].toUpperCase()}</span>`}
      <div class="stack">
        <h1>${profile.display_name}</h1>
        ${profile.bio && html`<p>${prose(profile.bio)}</p>`}
        ${profile.links.length > 0 && html`<ul class="profile__links" role="list" aria-label="Links">
          ${profile.links.map((link) => html`<li><a href="${link.url}" rel="me nofollow noopener">${link.label}</a></li>`)}
        </ul>`}
      </div>
    </section>
    <section class="section" aria-labelledby="posts-title"><div class="wrap stack">
      <h2 id="posts-title">Videos and tutorials</h2>
      ${posts.length === 0 ? html`<p>Nothing public yet.</p>` : html`<ul class="cards" role="list">
        ${posts.map((post) => html`<li class="card">
          <div class="card__picture">${post.content.poster && html`<img src="${home}/${post.slug}/files/poster.jpg" width="${post.content.width}" height="${post.content.height}" alt="" loading="lazy">`}</div>
          <h3 lang="${post.content.language}"><a href="${home}/${post.slug}">${post.title}</a></h3>
          <p>${facts(post)}</p>
          <p>${day(post.published_at)}</p>
        </li>`)}
      </ul>`}
    </div></section>`,
  });
};

const facts = ({ content }) => [content.steps.length && count(content.steps.length, 'step'), content.video && `${duration(content.durationMs)} video`].filter(Boolean).join(', ');

// MARK: - Tutorial

/**
 * The page itself, in the same order as the one the app exports (app/TutorialPage.swift).
 * `files` is where its video and pictures are.
 */
const tutorial = ({ post, files, profile, home }) => {
  const { content } = post;
  const video = `${files}/video.mp4`;
  return html`<article class="wrap tutorial" lang="${content.language}" ${content.rtl && html`dir="rtl"`}>
    <header class="stack">
      ${content.eyebrow && html`<p class="tutorial__eyebrow">${content.eyebrow}</p>`}
      <h1>${post.title}</h1>
      <p class="tutorial__by" lang="en" dir="ltr">By ${home ? html`<a href="${home}">${profile.display_name}</a>` : profile.display_name} · ${facts(post)}${post.published_at && html` · ${day(post.published_at)}`}</p>
      ${content.intro && html`<p class="tutorial__intro">${prose(content.intro)}</p>`}
    </header>
    ${content.video && html`<div class="tutorial__video">
      <video controls playsinline preload="metadata" width="${content.width}" height="${content.height}" ${content.poster && html`poster="${files}/poster.jpg"`} aria-label="${post.title}">
        <source src="${video}" type="video/mp4">
        ${content.captions && html`<track kind="captions" src="${files}/captions.vtt" srclang="${content.language}" label="${content.captionsAreSteps ? 'Step instructions' : content.languageName}" default>`}
        ${content.chapters && html`<track kind="chapters" src="${files}/chapters.vtt" srclang="${content.language}" label="Steps">`}
        <a href="${video}">Download the video</a>
      </video>
    </div>`}
    ${content.steps.length > 0 && html`<ol class="steps" role="list">${content.steps.map((step, i) => html`
      <li id="step-${i + 1}">
        <div class="steps__words">
          <h2><span class="steps__number"><span class="hidden" lang="en">Step </span>${i + 1}</span> ${step.title}</h2>
          ${step.instruction && html`<p>${prose(step.instruction)}</p>`}
          ${content.video && html`<p class="steps__watch" lang="en" dir="ltr"><a href="${video}#t=${(step.startMs / 1000).toFixed(2)}">Watch from ${clock(step.startMs)}<span class="hidden">, ${step.title}</span></a></p>`}
        </div>
        ${step.image && html`<img src="${files}/step-${i + 1}.jpg" width="${content.width}" height="${content.height}" alt="${step.alt || `Screenshot for step ${i + 1}, ${step.title}`}" loading="lazy">`}
      </li>`)}</ol>`}
    ${content.transcript.length > 0 && html`<details class="tutorial__transcript">
      <summary lang="en">Transcript</summary>
      ${content.transcript.map((part) => html`${part.title && html`<h2>${part.title}</h2>`}<p>${prose(part.text)}</p>`)}
    </details>`}
  </article>`;
};

/** `address` is this page's own address. `listed` is false for unlisted posts, which search engines must skip. */
export const tutorialPage = ({ post, profile, address, listed, env }) => {
  const about = post.content.intro.replace(/\s+/g, ' ').slice(0, 160) || `${facts(post)}, by ${profile.display_name}.`;
  const files = `${new URL(address).pathname}/files`;
  return page({
    title: `${post.title}: demo it`, description: about, site: env.SITE_ORIGIN,
    head: html`${listed && html`<link rel="canonical" href="${address}">`}
  <meta property="og:type" content="article">
  <meta property="og:title" content="${post.title}">
  <meta property="og:description" content="${about}">
  <meta property="og:url" content="${address}">
  ${post.content.poster && html`<meta property="og:image" content="${env.MY_ORIGIN}${files}/poster.jpg">`}`,
    body: html`${tutorial({ post, files, profile, home: profile.is_public ? `/${profile.username}` : null })}
    <p class="wrap tutorial__report"><a href="${env.SITE_ORIGIN}/report?page=${encodeURIComponent(address)}">Report this page</a></p>`,
  });
};

export const previewPage = ({ post, profile }) => page({
  title: `Preview of ${post.title}: demo it`, account: profile.username,
  body: html`<div class="wrap"><p class="notice">This is a preview only you can see. <a href="/account/posts/${post.id}">Back to editing</a></p></div>
    ${tutorial({ post, files: `/account/posts/${post.id}/files`, profile, home: null })}`,
});

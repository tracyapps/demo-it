// The parts every page shares. In these files, html`…` is ordinary HTML:
//   ${name}               puts a value in, made safe to show
//   ${test && html`…`}    shows something only when `test` is true
//   ${list.map(…)}        repeats something for each item

import { html } from 'hono/html';

export { html };

/**
 * A whole page. `account` is the username of whoever is signed in, and adds the account menu.
 * `site` is only needed on my.demoit.app, whose logo links back to demoit.app.
 */
export function page({ title, description, body, account, current, site = '', head, lang = 'en' }) {
  return html`<!DOCTYPE html>
<html lang="${lang}">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="color-scheme" content="light dark">
  <title>${title}</title>
  ${description && html`<meta name="description" content="${description}">`}
  <meta name="theme-color" content="#221030">
  <link rel="icon" href="/images/favicon.svg" type="image/svg+xml">
  <link rel="apple-touch-icon" href="/images/icon-180.png">
  <link rel="stylesheet" href="/css/style.css">
  ${head}
</head>
<body>
  <a class="skip-link" href="#main">Skip to content</a>
  <header class="site-header">
    <div class="wrap site-header__row">
      <a class="site-header__logo" href="${site}/"><img src="/images/logo.svg" width="1012" height="346" alt="demo it home"></a>
      ${account && html`<nav aria-label="Account">
        <ul class="site-nav" role="list">
          ${[['/account', 'Your posts'], ['/account/profile', 'Profile'], ['/account/settings', 'Settings']].map(([href, name]) => html`
            <li><a href="${href}" ${current === href && html`aria-current="page"`}>${name}</a></li>`)}
          <li><form method="post" action="/account/sign-out"><button class="site-nav__button">Sign out</button></form></li>
        </ul>
      </nav>`}
    </div>
  </header>
  <main id="main" tabindex="-1">${body}</main>
  <footer class="site-footer">
    <div class="wrap">
      <ul class="site-nav" role="list">
        <li><a href="${site}/roadmap">Roadmap</a></li>
        <li><a href="${site}/privacy">Privacy</a></li>
        <li><a href="${site}/terms">Terms</a></li>
        <li><a href="${site}/report">Report a page</a></li>
      </ul>
    </div>
  </footer>
</body>
</html>`;
}

/** A short page that only says something. */
export const message = ({ heading, text, link, site, account }) => page({
  title: `${heading}: demo it`, site, account,
  body: html`<section class="section"><div class="wrap stack">
    <h1>${heading}</h1>
    <p>${text}</p>
    ${link && html`<p><a href="${link.href}">${link.text}</a></p>`}
  </div></section>`,
});

// MARK: - Form parts

/**
 * What needs fixing, at the top of a form, with a link to each field. The page opens with the
 * keyboard and screen reader already here. `errors` is { fieldName: 'What to do' }.
 */
export const errorList = (errors, heading = 'That didn’t save yet') => errors && Object.keys(errors).length > 0 && html`
  <div class="notice notice--error" role="alert" tabindex="-1" autofocus>
    <h2>${heading}</h2>
    <ul>${Object.entries(errors).map(([name, text]) => html`<li>${name === 'form' ? text : html`<a href="#${name}">${text}</a>`}</li>`)}</ul>
  </div>`;

export const saved = (text) => text && html`<p class="notice" role="status" tabindex="-1" autofocus>${text}</p>`;

/** Puts "Error" or the good news first in the tab's title, which screen readers say as a page opens. */
export const titled = (title, { errors, done } = {}) => `${errors && Object.keys(errors).length ? 'Error: ' : ''}${done ? `${done} ` : ''}${title}: demo it`;

/** A label, its hint, any error, and the field. `attributes` is extra HTML for the input. */
export function field({ name, label, hint, value = '', errors = {}, type = 'text', rows, attributes = '' }) {
  const error = errors[name];
  const about = [hint && `${name}-hint`, error && `${name}-error`].filter(Boolean).join(' ');
  const shared = html`id="${name}" name="${name}" ${about && html`aria-describedby="${about}"`} ${error && html`aria-invalid="true"`} ${attributes}`;
  return html`<div class="field">
    <label for="${name}">${label}</label>
    ${hint && html`<p class="field__hint" id="${name}-hint">${hint}</p>`}
    ${error && html`<p class="field__error" id="${name}-error">${error}</p>`}
    ${rows ? html`<textarea ${shared} rows="${rows}">
${value}</textarea>` : html`<input type="${type}" ${shared} value="${value}">`}
  </div>`;
}

const VISIBILITY = {
  public: ['Public', 'Anyone can see it, and it’s listed on your profile.'],
  unlisted: ['Unlisted', 'Only people with the link can see it. It isn’t listed anywhere.'],
  private: ['Private', 'Only you can see it, here in your account.'],
};
export const visibilityName = (visibility) => VISIBILITY[visibility][0];

export const visibilityChoice = ({ legend, value }) => html`<fieldset class="choices">
  <legend>${legend}</legend>
  ${Object.entries(VISIBILITY).map(([key, [name, about]]) => html`<div class="choice">
    <input type="radio" id="visibility-${key}" name="visibility" value="${key}" aria-describedby="visibility-${key}-hint" ${value === key && 'checked'}>
    <label for="visibility-${key}">${name}</label>
    <p class="field__hint" id="visibility-${key}-hint">${about}</p>
  </div>`)}
</fieldset>`;

// MARK: - Small things

const days = new Intl.DateTimeFormat('en-US', { dateStyle: 'long', timeZone: 'UTC' });
export const day = (time) => html`<time datetime="${new Date(time).toISOString().slice(0, 10)}">${days.format(time)}</time>`;

export const count = (number, one, many = `${one}s`) => `${number} ${number === 1 ? one : many}`;

/** A web address without the "https://". */
export const short = (address) => address.replace(/^https?:\/\//, '');

export const megabytes = (bytes) => (bytes >= 1e9 ? `${(bytes / 1e9).toFixed(1)} GB` : `${Math.ceil(bytes / 1e6)} MB`);

/** "45 s" or "2 min 5 s", as the app writes it. */
export function duration(ms) {
  const seconds = Math.round(ms / 1000);
  if (seconds < 60) return `${seconds} s`;
  return `${Math.floor(seconds / 60)} min${seconds % 60 ? ` ${seconds % 60} s` : ''}`;
}

export const clock = (ms) => `${Math.floor(ms / 60_000)}:${String(Math.floor(ms / 1000) % 60).padStart(2, '0')}`;

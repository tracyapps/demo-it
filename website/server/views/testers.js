// Asking to test demo it, and the owner's page for inviting people.

import { count, day, errorList, field, html, page, saved, titled } from './layout.js';

const emailField = html`required maxlength="254" autocapitalize="none" autocorrect="off" spellcheck="false"`;

export const testingPage = ({ values, errors, opened }) => page({
  title: titled('Test demo it', { errors }),
  description: 'Ask for an invitation to test demo it, a Mac app for recording your screen and sharing it as a captioned video or a step-by-step page.',
  body: html`<section class="section"><div class="wrap wrap--narrow stack">
    <h1>Help test demo it</h1>
    <p>We’re inviting a few people at a time. You’d use demo it for something real, then tell us what was confusing, slow or broken.</p>
    ${errorList(errors, 'That wasn’t sent yet')}
    <form method="post" action="/testing" class="form">
      ${field({ name: 'email', label: 'Email address', value: values.email, errors, type: 'email', attributes: html`${emailField} autocomplete="email"` })}
      ${field({ name: 'about', label: 'What would you like to show people? (optional)', hint: 'For example, how to use your app, or answers to questions you get a lot.', value: values.about, errors, rows: 4, attributes: html`maxlength="500"` })}
      <!-- A trap for robots, which fill in every field. It's out of sight, out of the tab order and hidden from screen readers. -->
      <div class="hidden" aria-hidden="true">
        <label for="website">Leave this empty</label>
        <input type="text" id="website" name="website" tabindex="-1" autocomplete="off">
      </div>
      <input type="hidden" name="opened" value="${opened}">
      <p>We only use your address to invite you. <a href="/privacy#testing">What we keep, and for how long</a></p>
      <button class="button">Ask to test</button>
    </form>
    <h2>What you need</h2>
    <ul class="ticks" role="list">
      <li>macOS 26 or later</li>
      <li>A Mac with Apple silicon. demo it is built for Intel too, but nobody has tried it on one yet.</li>
      <li>Some patience: things will break, so keep copies of anything you can’t record again.</li>
    </ul>
  </div></section>`,
});

// MARK: - For the owner

const button = (action, email, text, kind = 'link-button') => html`<form method="post" action="/account/testers/${action}">
  <input type="hidden" name="email" value="${email}">
  <button class="${kind}">${text}<span class="hidden"> ${email}</span></button>
</form>`;

const row = (tester, extra, actions) => html`<li class="post-row">
  <div>
    <h3>${tester.email}</h3>
    ${tester.about && html`<p class="tester__about">${tester.about}</p>`}
    <p>${extra}</p>
  </div>
  <div class="actions">${actions}</div>
</li>`;

const asked = (tester) => html`Asked ${day(tester.created_at)}`;

export const testersPage = ({ profile, interested, spam, invited, inSettings, values = { send: true }, errors, done }) => page({
  title: titled('Testers', { errors, done }), account: profile.username,
  body: html`<section class="section"><div class="wrap wrap--form stack">
    <p><a href="/account">Your posts</a></p>
    <h1>Testers</h1>
    ${saved(done)}
    ${errorList(errors)}

    <h2>Invite someone</h2>
    <p>An invitation lets that address make an account.</p>
    <form method="post" action="/account/testers/invite" class="form">
      ${field({ name: 'email', label: 'Their email address', value: values.email, errors, type: 'email', attributes: html`${emailField} autocomplete="off"` })}
      ${field({ name: 'note', label: 'Add a note (optional)', hint: 'It goes in the email. A good place for the download link.', value: values.note, errors, rows: 3, attributes: html`maxlength="1000"` })}
      <div class="choice">
        <input type="checkbox" id="send" name="send" value="yes" ${values.send && 'checked'}>
        <label for="send">Email the invitation to them</label>
      </div>
      <button class="button">Invite</button>
    </form>

    <h2>Asked to test (${interested.length})</h2>
    ${interested.length === 0 ? html`<p>Nobody is waiting. People who fill in the form at <a href="/testing">demoit.app/testing</a> show up here.</p>`
    : html`<p>Invite sends the standard email. To add a note, use the form above with the same address.</p>
      <ul class="posts" role="list">${interested.map((t) => row(t, asked(t), html`
        <form method="post" action="/account/testers/invite">
          <input type="hidden" name="email" value="${t.email}"><input type="hidden" name="send" value="yes">
          <button class="button button--quiet">Invite<span class="hidden"> ${t.email}</span></button>
        </form>
        ${button('remove', t.email, 'Remove')}`))}</ul>`}

    <h2>Invited (${invited.length})</h2>
    ${inSettings > 0 && html`<p>${count(inSettings, 'more address', 'more addresses')} can sign in through the <code>INVITED_EMAILS</code> setting in Cloudflare.</p>`}
    ${invited.length > 0 && html`<ul class="posts" role="list">${invited.map((t) => row(t,
      html`Invited ${day(t.updated_at)}. ${t.joined ? 'Has an account.' : 'Hasn’t made an account yet.'}`,
      button('remove', t.email, t.joined ? 'Remove from this list' : 'Take back')))}</ul>`}

    <h2>Probably spam (${spam.length})</h2>
    ${spam.length === 0 ? html`<p>Nothing here.</p>` : html`
      <p>These looked automated. Check for real people now and then: each one is deleted after 30 days.</p>
      <details><summary>Show ${count(spam.length, 'request')}</summary>
        <ul class="posts" role="list">${spam.map((t) => row(t, asked(t), html`${button('not-spam', t.email, 'Not spam')}${button('remove', t.email, 'Delete')}`))}</ul>
      </details>
      <form method="post" action="/account/testers/clear-spam"><button class="button button--quiet">Delete all spam</button></form>`}
  </div></section>`,
});

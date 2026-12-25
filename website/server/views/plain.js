// Privacy, terms and the "report a page" form.
// DRAFTS: read these carefully before accounts open to everyone. They describe what the code does,
// so if you change one, check the other still matches.

import { errorList, field, html, page, titled } from './layout.js';

const words = (title, body) => page({ title: `${title}: demo it`, body: html`<section class="section"><div class="wrap wrap--form stack prose">${body}</div></section>` });

const contact = (env) => (env.CONTACT_EMAIL ? html`Email <a href="mailto:${env.CONTACT_EMAIL}">${env.CONTACT_EMAIL}</a>.` : html`Use the <a href="/report">report form</a>.`);

export const privacyPage = (env) => words('Privacy', html`
  <h1>Privacy</h1>
  <p>Last changed December 25, 2026.</p>

  <h2>Without an account</h2>
  <p>demo it works on your Mac without an account. Recordings, transcripts and exports stay there. This website sets no cookies until you sign in, and has no trackers or ads.</p>

  <h2>With an account</h2>
  <p>We keep:</p>
  <ul>
    <li>your email address, to sign you in and to answer you</li>
    <li>your username, and whatever you add to your profile</li>
    <li>the tutorials you publish: their words, pictures, captions and video</li>
    <li>the name of each Mac you connect, and the last day it was used</li>
    <li>when you agreed to the terms</li>
  </ul>
  <p>One cookie keeps you signed in for up to 30 days after your last visit. Another remembers your email address for a few minutes while you type in your code.</p>
  <p>Your email address is never shown on your profile or posts. We don’t sell anything about you, and an account doesn’t sign you up for news.</p>

  <h2 id="testing">If you ask to test demo it</h2>
  <p>We keep your email address and what you tell us, to decide who to invite and to send the invitation. We don’t use it for anything else. It’s deleted after a year${env.CONTACT_EMAIL ? ', or sooner if you ask' : ''}. Requests that look like spam are deleted after 30 days.</p>

  <h2>What gets uploaded, and who sees it</h2>
  <p>Nothing leaves your Mac until you choose to publish it.</p>
  <ul>
    <li><strong>Private</strong> posts are shown only to you. They’re stored on our service, so they aren’t encrypted in a way that stops us from opening them. We only would to fix a problem you ask about, or if the law requires it.</li>
    <li><strong>Unlisted</strong> posts are shown to anyone with the link, and people can pass the link on.</li>
    <li><strong>Public</strong> posts are shown to everyone.</li>
  </ul>
  <p>A profile that’s off isn’t shown, but your name still appears on posts you share.</p>

  <h2>Who helps us run this</h2>
  <ul>
    <li><a href="https://www.cloudflare.com/privacypolicy/">Cloudflare</a> runs the website and stores accounts and posts. Like any web host, it handles the network address of each visitor.</li>
    <li><a href="https://resend.com/legal/privacy-policy">Resend</a> sends our emails, such as sign-in codes.</li>
  </ul>
  <p>To stop abuse we count sign-in attempts, reports and requests to test. Those counts use scrambled addresses, and are cleared within about two days. If you report a page, we keep what you wrote, and your email address if you gave it, so we can answer you.</p>

  <h2>Leaving</h2>
  <p>You can download your details or delete your account in Settings. Deleting removes your account, posts, pictures and video right away. Backups of the database are gone within 30 days.</p>

  <h2>Questions</h2>
  <p>${contact(env)}</p>`);

export const termsPage = (env) => words('Terms', html`
  <h1>Terms</h1>
  <p>Last changed December 24, 2026. These cover demo it accounts and anything published on my.demoit.app.</p>

  <h2>What’s yours stays yours</h2>
  <p>You own what you publish. You let us store it and show it to the people you choose, and that ends when you delete it.</p>

  <h2>Before you publish</h2>
  <ul>
    <li>Check for private things on screen, such as names, messages, passwords and addresses.</li>
    <li>Only publish what you have the right to share, and get the OK of people who appear in it.</li>
  </ul>

  <h2>What isn’t allowed</h2>
  <ul>
    <li>Harassing, threatening or demeaning people</li>
    <li>Sharing someone’s private information</li>
    <li>Pretending to be another person or business</li>
    <li>Scams, malware, or anything illegal</li>
    <li>Sexual content, or anything that harms children</li>
    <li>Copying other people’s work without permission</li>
  </ul>
  <p>Anyone can <a href="/report">report a page</a>. We may hide a page while we look at a report, and close accounts that break these rules. If you think we got it wrong, tell us and a person will look again.</p>

  <h2>What to expect from us</h2>
  <p>demo it is new and still being tested. Hosting is free for now, with a limit on storage. Things may break or change, so keep your projects on your Mac. If we ever have to stop hosting, we’ll email you first and give you time to save your pages.</p>

  <h2>Questions</h2>
  <p>${contact(env)}</p>`);

export const REASONS = {
  privacy: 'It shows someone’s private information',
  harassment: 'It harasses or threatens someone',
  pretending: 'It pretends to be someone else',
  scam: 'It’s a scam, spam or malware',
  copyright: 'It uses work without permission',
  other: 'Something else',
};

export const reportPage = ({ values, errors, my }) => page({
  title: titled('Report a page', { errors }),
  body: html`<section class="section"><div class="wrap wrap--narrow stack">
    <h1>Report a page</h1>
    <p>Tell us about a profile or tutorial that shouldn’t be here. We don’t tell its owner who reported it.</p>
    ${errorList(errors)}
    <form method="post" action="/report" class="form">
      ${field({ name: 'page', label: 'Address of the page', hint: `It starts with ${my}/`, value: values.page, errors, attributes: html`required maxlength="300" inputmode="url" autocapitalize="none" autocorrect="off" spellcheck="false"` })}
      <fieldset class="choices" id="reason" ${errors?.reason && html`aria-describedby="reason-error"`}>
        <legend>What’s wrong with it?</legend>
        ${errors?.reason && html`<p class="field__error" id="reason-error">${errors.reason}</p>`}
        ${Object.entries(REASONS).map(([key, text]) => html`<div class="choice">
          <input type="radio" id="reason-${key}" name="reason" value="${key}" required ${values.reason === key && 'checked'}>
          <label for="reason-${key}">${text}</label>
        </div>`)}
      </fieldset>
      ${field({ name: 'details', label: 'Anything that helps us find it (optional)', hint: 'For example, the step or the time in the video.', value: values.details, errors, rows: 4, attributes: html`maxlength="1000"` })}
      ${field({ name: 'email', label: 'Your email address (optional)', hint: 'Only if you’d like a reply.', value: values.email, errors, type: 'email', attributes: html`maxlength="254" autocomplete="email" autocapitalize="none" autocorrect="off" spellcheck="false"` })}
      <button class="button">Send report</button>
    </form>
  </div></section>`,
});

import { errorList, field, html, page, short, titled } from './layout.js';

const narrow = (body) => html`<section class="section"><div class="wrap wrap--narrow stack">${body}</div></section>`;

export const emailPage = ({ email, errors, inviteOnly }) => page({
  title: titled('Sign in', { errors }),
  body: narrow(html`
    <h1>Sign in or make an account</h1>
    <p>There’s no password. We email you a code, and you type it in here.</p>
    ${inviteOnly && html`<p>Accounts are by invitation while demo it is being tested.</p>`}
    ${errorList(errors)}
    <form method="post" action="/account/sign-in" class="form">
      ${field({ name: 'email', label: 'Email address', value: email, errors, type: 'email',
        attributes: html`required maxlength="254" autocomplete="email" autocapitalize="none" autocorrect="off" spellcheck="false"` })}
      <button class="button">Email me a code</button>
    </form>
    <p>You can record, edit and export with demo it without an account. You need one to put tutorials online.</p>`),
});

export const codePage = ({ email, errors, inviteOnly, minutes }) => page({
  title: titled('Enter your code', { errors }),
  body: narrow(html`
    <h1>Enter your code</h1>
    <p>${inviteOnly
      ? html`If <strong>${email}</strong> has an account or an invitation, a six-digit code is on its way there.`
      : html`We sent a six-digit code to <strong>${email}</strong>.`} It works once, for ${minutes} minutes.</p>
    ${errorList(errors)}
    <form method="post" action="/account/code" class="form">
      ${field({ name: 'code', label: 'Six-digit code', errors,
        attributes: html`required inputmode="numeric" autocomplete="one-time-code" maxlength="12" class="code-input"` })}
      <button class="button">Sign in</button>
    </form>
    <p>No email? Check your spam folder, or <a href="/account/sign-in">try again</a>.</p>`),
});

export const welcomePage = ({ values, errors, my }) => page({
  title: titled('Finish your account', { errors }),
  body: narrow(html`
    <h1>Finish your account</h1>
    ${errorList(errors)}
    <form method="post" action="/account/welcome" class="form">
      ${field({ name: 'displayName', label: 'Name to show', hint: 'Your name, a nickname or your business.', value: values.displayName, errors,
        attributes: html`required maxlength="80" autocomplete="name"` })}
      ${field({ name: 'username', label: 'Username', hint: `Used in your web address, like ${short(my)}/username. Letters a to z, numbers and hyphens.`, value: values.username, errors,
        attributes: html`required minlength="3" maxlength="30" autocomplete="username" autocapitalize="none" autocorrect="off" spellcheck="false"` })}
      <div class="choice">
        <input type="checkbox" id="terms" name="terms" value="yes" required ${errors?.terms && html`aria-invalid="true" aria-describedby="terms-error"`}>
        <label for="terms">I agree to the terms</label>
        ${errors?.terms && html`<p class="field__error" id="terms-error">${errors.terms}</p>`}
      </div>
      <p>Read the <a href="/terms">terms</a> and <a href="/privacy">what we keep about you</a>. Making an account doesn’t sign you up for any news or offers.</p>
      <button class="button">Create account</button>
    </form>
    <p>Your profile page stays hidden until you turn it on.</p>`),
});

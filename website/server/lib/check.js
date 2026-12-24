// Checks what people type and what the app sends. Nothing is saved without passing through here.

export const VISIBILITIES = ['public', 'unlisted', 'private'];

// Names that would be confusing or could pretend to be part of demo it.
const RESERVED = new Set(`about abuse account accounts admin administrator api app apps appcast assets avatar billing blog
  connect contact css demo demo-it demoit download downloads exp exp-design expdesign favicon files fonts header help home
  images legal login logout mail me mod moderator my news null official post posts privacy profile report robots root
  security settings sign-in sign-out signin signup site staff status support system team terms test tutorials undefined
  unlisted user username users video videos webmaster www`.split(/\s+/));

/** One line of text: trimmed, with line breaks and invisible control characters taken out. */
export const line = (value) => (typeof value === 'string' ? value.replace(/[\p{Cc}\u2028\u2029]+/gu, ' ').trim() : '');

/** Text that can have several lines. */
export const lines = (value) => (typeof value === 'string'
  ? value.replace(/\r\n?/g, '\n').replace(/[^\P{Cc}\n\t]+/gu, '').trim() : '');

export const isEmail = (value) => value.length <= 254 && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);

/** Says what's wrong with a username, or returns null when it's fine. */
export function usernameProblem(name) {
  if (!name) return 'Enter a username.';
  if (!/^[a-z0-9-]+$/.test(name)) return 'Use only letters a to z, numbers and hyphens in the username.';
  if (name.length < 3 || name.length > 30) return 'Make the username 3 to 30 characters long.';
  if (/^-|-$|--/.test(name)) return 'Start and end the username with a letter or number, with no hyphens side by side.';
  if (RESERVED.has(name)) return 'That username isn’t available. Choose another.';
  return null;
}

/** Turns what was typed ("mastodon.social/@me") into a safe web address, or null. */
export function webAddress(value) {
  const typed = line(value);
  if (!typed || typed.length > 300) return null;
  try {
    const url = new URL(/^[a-z][a-z0-9+.-]*:/i.test(typed) ? typed : `https://${typed}`);
    if (!['https:', 'http:'].includes(url.protocol) || url.username || url.password || !url.hostname.includes('.')) return null;
    return url.href;
  } catch { return null; }
}

/** The readable end of a tutorial's address, made from its title. */
export function slugFrom(title) {
  const slug = title.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase()
    .replace(/['’]/g, '').replace(/[^a-z0-9]+/g, '-').slice(0, 60).replace(/^-+|-+$/g, '');
  return !slug || slug === 'unlisted' ? 'tutorial' : slug;
}

// MARK: - Tutorials

export const FILE_NAMES = /^(video\.mp4|poster\.jpg|captions\.vtt|chapters\.vtt|step-[1-9]\d{0,2}\.jpg)$/;

const number = (value, max) => (Number.isFinite(value) ? Math.min(Math.max(Math.round(value), 0), max) : 0);

/**
 * Checks a tutorial sent by the app and keeps only the parts we know.
 * Returns { title, content } or { problem } in words the app can show.
 */
export function checkTutorial(sent) {
  if (!sent || typeof sent !== 'object' || Array.isArray(sent)) return { problem: 'The tutorial is missing.' };
  const title = line(sent.title);
  if (!title) return { problem: 'Give the tutorial a title.' };
  if (title.length > 120) return { problem: 'Shorten the title to 120 characters.' };

  const language = typeof sent.language === 'string' && /^[a-z]{2,3}(-[a-z0-9]{2,8})*$/i.test(sent.language) ? sent.language : 'en';
  const list = (value) => (Array.isArray(value) ? value : []);
  if (list(sent.steps).length > 200) return { problem: 'A tutorial can have up to 200 steps.' };

  const content = {
    eyebrow: line(sent.eyebrow).slice(0, 80),
    intro: lines(sent.intro).slice(0, 2000),
    language,
    languageName: line(sent.languageName).slice(0, 60) || language,
    rtl: sent.rtl === true,
    durationMs: number(sent.durationMs, 86_400_000),
    width: number(sent.width, 10_000) || 1080,
    height: number(sent.height, 10_000) || 1920,
    video: sent.video === true,
    poster: sent.poster === true,
    captions: sent.captions === true,
    captionsAreSteps: sent.captionsAreSteps === true,
    chapters: sent.chapters === true,
    steps: list(sent.steps).map((step, i) => ({
      title: line(step?.title).slice(0, 200) || `Step ${i + 1}`,
      instruction: lines(step?.instruction).slice(0, 2000),
      alt: line(step?.alt).slice(0, 500),
      startMs: number(step?.startMs, 86_400_000),
      image: step?.image === true, // its file is step-1.jpg for the first step, and so on
    })),
    transcript: list(sent.transcript).slice(0, 200)
      .map((part) => ({ title: line(part?.title).slice(0, 200), text: lines(part?.text).slice(0, 20_000) }))
      .filter((part) => part.text),
  };
  if (!content.video && !content.steps.length) return { problem: 'Add a video or at least one step.' };
  return { title, content };
}

/** Every file a tutorial's page needs. */
export function filesFor(content) {
  return [
    content.video && 'video.mp4',
    content.poster && 'poster.jpg',
    content.video && content.captions && 'captions.vtt',
    content.video && content.chapters && 'chapters.vtt',
    ...content.steps.map((step, i) => step.image && `step-${i + 1}.jpg`),
  ].filter(Boolean);
}

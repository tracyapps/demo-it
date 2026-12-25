// Makes public/roadmap.html from the "Public roadmap" section of docs/ROADMAP.md, inside pages/roadmap.html.
// Runs with every build. If the section can't be read it stops the build, so the page that's already online stays up.

import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const HEADINGS = ['Now', 'Next', 'Later', 'Shipped'];
const ABOUT = { Now: 'What we’re working on.', Next: 'What we plan to do after that.', Later: 'Ideas we like. They may change, or not happen.', Shipped: 'Finished, newest first.' };

const safe = (text) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '’');
const days = new Intl.DateTimeFormat('en-US', { dateStyle: 'long', timeZone: 'UTC' });

/** { Now: [{ title, text, date }], … } from the Markdown. */
export function readRoadmap(markdown) {
  const section = /^## Public roadmap$([\s\S]*?)(?=^## |(?![\s\S]))/m.exec(markdown.replace(/\r/g, ''))?.[1];
  if (!section) throw new Error('docs/ROADMAP.md has no "## Public roadmap" section');
  const roadmap = Object.fromEntries(HEADINGS.map((name) => [name, []]));
  let heading;
  for (const row of section.replace(/<!--[\s\S]*?-->/g, '').split('\n').map((text) => text.trim()).filter(Boolean)) {
    if (row.startsWith('### ')) {
      heading = row.slice(4);
      if (!roadmap[heading]) throw new Error(`"${heading}" isn't a roadmap heading. Use ${HEADINGS.join(', ')}`);
      continue;
    }
    const item = /^- \*\*(?:(\d{4}-\d{2}-\d{2}): )?(.+?)\*\*\s*(.*)$/.exec(row);
    if (!item || !heading) throw new Error(`Can't read this roadmap line: ${row}`);
    if ((heading === 'Shipped') !== Boolean(item[1])) throw new Error(`Only Shipped items have a date, and they all need one: ${row}`);
    roadmap[heading].push({ date: item[1], title: item[2].replace(/\.$/, ''), text: item[3] });
  }
  return roadmap;
}

export const roadmapHTML = (roadmap) => HEADINGS.filter((name) => roadmap[name].length).map((name) => `
      <section class="stage stage--${name.toLowerCase()}" aria-labelledby="${name.toLowerCase()}">
        <div class="stage__name">
          <h2 id="${name.toLowerCase()}">${name}</h2>
          <p>${ABOUT[name]}</p>
        </div>
        <ul class="stage__items" role="list">${roadmap[name].map(({ date, title, text }) => `
          <li>
            <h3>${safe(title)}</h3>
            <p>${safe(text)}</p>${date ? `
            <p class="stage__date"><time datetime="${date}">${days.format(new Date(date))}</time></p>` : ''}
          </li>`).join('')}
        </ul>
      </section>`).join('');

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const file = (path) => new URL(path, import.meta.url);
  const page = readFileSync(file('../pages/roadmap.html'), 'utf8');
  if (!page.includes('<!-- roadmap -->')) throw new Error('pages/roadmap.html has lost its <!-- roadmap --> line');
  writeFileSync(file('../public/roadmap.html'), page.replace('<!-- roadmap -->', () => roadmapHTML(readRoadmap(readFileSync(file('../../docs/ROADMAP.md'), 'utf8')))));
}

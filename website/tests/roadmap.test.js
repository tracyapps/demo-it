// The roadmap page is made from docs/ROADMAP.md, so these check that file too.

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { readRoadmap, roadmapHTML } from '../scripts/roadmap.js';

test('the real roadmap can be read, and the work log stays off the page', () => {
  const roadmap = readRoadmap(readFileSync(new URL('../../docs/ROADMAP.md', import.meta.url), 'utf8'));
  assert.ok(roadmap.Now.length > 0);
  const dates = roadmap.Shipped.map((item) => item.date);
  assert.deepEqual(dates, dates.toSorted().reverse(), 'Shipped is newest first');
  assert.doesNotMatch(roadmapHTML(roadmap), /Progress log|Owner|VMAF/);
});

test('mistakes stop the build instead of publishing something odd', () => {
  const read = (text) => () => readRoadmap(`# Roadmap\n\n## Public roadmap\n\n${text}\n\n## Progress log\n- private`);
  assert.throws(() => readRoadmap('# Roadmap'), /no "## Public roadmap"/);
  assert.throws(read('### Soon'), /isn't a roadmap heading/);
  assert.throws(read('### Now\n\nJust words'), /Can't read/);
  assert.throws(read('### Shipped\n- **No date.** Text'), /date/);
  assert.match(roadmapHTML(read('### Now\n- **Tags <b>.** A & B')()), /Tags &lt;b&gt;<\/h3>[\s\S]*A &amp; B/);
});

// scripts/release.sh keeps these together. This catches a release where one was missed.

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { INSTALLER } from '../server/data/testers.js';

test('invitations link to the newest version in the update list', () => {
  const feed = readFileSync(new URL('../public/appcast.xml', import.meta.url), 'utf8');
  const newest = feed.match(/<sparkle:shortVersionString>([^<]+)</)[1];
  assert.equal(INSTALLER, `https://github.com/tracyapps/demo-it/releases/download/v${newest}/demo-it-${newest}.dmg`);
});

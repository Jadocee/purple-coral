// The files the job leaves for the scripts and the services beside it: whole,
// or the one before.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { writeWhole } from '../src/files.js';

test('a file is written once, for the job alone to read', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'household-files-'));
  try {
    const file = path.join(dir, 'bills.json');
    assert.equal(writeWhole(file, 'one'), true);
    assert.equal(writeWhole(file, 'one'), false, 'it says the same already');
    assert.equal(writeWhole(file, 'two'), true);
    assert.equal(fs.readFileSync(file, 'utf8'), 'two');
    assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('a file the disk cannot take whole is an error, and the one before it stays', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'household-files-'));
  try {
    const file = path.join(dir, 'bills.json');
    writeWhole(file, 'yesterday');
    // A limit on a file's size cuts a write short part way, with no error
    // until the next, as a disk that fills does.
    const script = `import { writeWhole } from ${JSON.stringify(new URL('../src/files.js', import.meta.url).href)};
      try { writeWhole(process.argv[1], 'x'.repeat(100_000)); process.stdout.write('written'); } catch (e) { process.stdout.write(e.code); }`;
    const run = spawnSync('sh', ['-c', 'ulimit -f 8 && exec "$@"', 'sh', process.execPath, '--input-type=module', '-e', script, file], { encoding: 'utf8' });
    assert.equal(run.stdout, 'EFBIG', run.stderr);
    assert.deepEqual(fs.readdirSync(dir), ['bills.json']);
    assert.equal(fs.readFileSync(file, 'utf8'), 'yesterday');
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

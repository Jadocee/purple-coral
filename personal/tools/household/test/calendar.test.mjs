// The bills' calendar server, in-process on a port of its own: the calendar
// at its secret path alone, a health check, and nothing else.

import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { NAME, calendarServer } from '../src/calendar.js';

const TOKEN = 'a'.repeat(64);
const ICS = 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n';
const here = path.dirname(fileURLToPath(import.meta.url));
let dir;
let server;
let base;

before(async () => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), 'household-calendar-test-'));
  server = calendarServer({ token: TOKEN, dir });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  base = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  await new Promise((resolve) => server.close(resolve));
  fs.rmSync(dir, { recursive: true, force: true });
});

const get = (target, init = {}) => fetch(`${base}${target}`, { redirect: 'manual', ...init });
const write = (text) => fs.writeFileSync(path.join(dir, NAME), text, { mode: 0o600 });
const remove = () => fs.rmSync(path.join(dir, NAME), { force: true, recursive: true });

test('the health check answers without the token', async () => {
  const r = await get('/health');
  assert.equal(r.status, 200);
  assert.equal(await r.text(), 'ok\n');
  const head = await get('/health', { method: 'HEAD' });
  assert.equal(head.status, 200);
  assert.equal(await head.text(), '');
});

test('the calendar is served at the token\'s path alone', async () => {
  write(ICS);
  const r = await get(`/${TOKEN}/${NAME}`);
  assert.equal(r.status, 200);
  assert.equal(r.headers.get('content-type'), 'text/calendar; charset=utf-8');
  assert.equal(r.headers.get('cache-control'), 'private, no-cache');
  assert.equal(r.headers.get('x-content-type-options'), 'nosniff');
  assert.equal(await r.text(), ICS);
  assert.equal((await get(`/${TOKEN}/${NAME}?refresh=1`)).status, 200, 'a query a calendar app adds');
  for (const wrong of [`/${'b'.repeat(64)}/${NAME}`, `/${TOKEN}`, `/${TOKEN}/`, `/${TOKEN}/other.ics`, `/${TOKEN.slice(1)}/${NAME}`,
    `/${TOKEN}/${NAME}/`, `//${TOKEN}/${NAME}`, `/${TOKEN.toUpperCase()}/${NAME}`, '/', '/calendar/bills.ics']) {
    const miss = await get(wrong);
    assert.equal(miss.status, 404, wrong);
    assert.equal(await miss.text(), 'Not found\n');
  }
});

test('an unchanged calendar answers 304 to its tag, and HEAD carries no body', async () => {
  write(ICS);
  const first = await get(`/${TOKEN}/${NAME}`);
  await first.arrayBuffer();
  const tag = first.headers.get('etag');
  assert.match(tag, /^"[0-9a-f]{32}"$/);
  const again = await get(`/${TOKEN}/${NAME}`, { headers: { 'If-None-Match': tag } });
  assert.equal(again.status, 304);
  write(`${ICS} `);
  const changed = await get(`/${TOKEN}/${NAME}`, { headers: { 'If-None-Match': tag } });
  assert.equal(changed.status, 200);
  assert.notEqual(changed.headers.get('etag'), tag);
  await changed.arrayBuffer();
  const head = await get(`/${TOKEN}/${NAME}`, { method: 'HEAD' });
  assert.equal(head.status, 200);
  assert.equal(await head.text(), '');
});

test('no calendar, a link in its place, a folder or one too large answers 503', async () => {
  remove();
  const none = await get(`/${TOKEN}/${NAME}`);
  assert.equal(none.status, 503);
  assert.equal(none.headers.get('retry-after'), '3600');
  await none.arrayBuffer();
  const elsewhere = path.join(dir, 'elsewhere.ics');
  fs.writeFileSync(elsewhere, ICS);
  fs.symlinkSync(elsewhere, path.join(dir, NAME));
  assert.equal((await get(`/${TOKEN}/${NAME}`)).status, 503, 'a link is not followed');
  remove();
  fs.mkdirSync(path.join(dir, NAME));
  assert.equal((await get(`/${TOKEN}/${NAME}`)).status, 503, 'a folder');
  remove();
  write('x'.repeat((4 << 20) + 1));
  assert.equal((await get(`/${TOKEN}/${NAME}`)).status, 503, 'larger than 4 MiB');
  remove();
});

test('only GET and HEAD', async () => {
  write(ICS);
  for (const method of ['POST', 'PUT', 'DELETE', 'OPTIONS']) {
    const r = await get(`/${TOKEN}/${NAME}`, { method });
    assert.equal(r.status, 405, method);
    assert.equal(r.headers.get('allow'), 'GET, HEAD');
    await r.arrayBuffer();
  }
});

test('a token that is not 64 hexadecimal characters is refused, and the server does not start', () => {
  for (const token of ['', 'a'.repeat(63), 'g'.repeat(64), `${'a'.repeat(64)}\n`]) {
    assert.throws(() => calendarServer({ token, dir }), /HOUSEHOLD_BILLS_CALENDAR_TOKEN/);
  }
  const r = spawnSync(process.execPath, [path.join(here, '..', 'src', 'calendar.js')], {
    env: { PATH: process.env.PATH, HOUSEHOLD_BILLS_CALENDAR_TOKEN: 'short' }, encoding: 'utf8', timeout: 20_000,
  });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /^HOUSEHOLD_BILLS_CALENDAR_TOKEN is not 64 hexadecimal characters: scripts\/setup\.sh makes it/);
});

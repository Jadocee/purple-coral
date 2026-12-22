// The bills' calendar (docs/06-household.md, section 14):
// calendar/bills.ics, which the bills command writes, served to the
// household's phones at /<HOUSEHOLD_BILLS_CALENDAR_TOKEN>/bills.ics. A phone's calendar subscribes by
// its address alone and passes no sign-in, so the token in the path is the
// credential, as a calendar's secret address is. Any other path answers 404,
// a wrong token as a missing page, and no path is ever logged. /health
// answers the stack's health check and the Pi's. The bills service runs this
// in the job's own image, read only, on the folder alone.

import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

/** The calendar's name, in the folder and in the path. */
export const NAME = 'bills.ics';
/** The port the server listens on inside its container. */
export const PORT = 8080;
/** A calendar larger than this is no calendar the job writes. */
const LIMIT = 4 << 20;
const TOKEN = /^[0-9a-f]{64}$/;

const digest = (text) => crypto.createHash('sha256').update(text).digest();

/**
 * The calendar, read without following a link someone put in its place.
 * @param {string} dir
 * @returns {Buffer|null} null while there is none
 */
function readCalendar(dir) {
  let fd;
  try {
    fd = fs.openSync(path.join(dir, NAME), fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
  } catch (e) {
    if (e.code === 'ENOENT' || e.code === 'ELOOP') return null;
    throw e;
  }
  try {
    const stat = fs.fstatSync(fd);
    if (!stat.isFile() || stat.size > LIMIT) return null;
    return fs.readFileSync(fd);
  } finally {
    fs.closeSync(fd);
  }
}

/**
 * @param {{token: string, dir: string}} options
 * @returns {http.Server}
 */
export function calendarServer({ token, dir }) {
  if (!TOKEN.test(token)) throw new Error('HOUSEHOLD_BILLS_CALENDAR_TOKEN is not 64 hexadecimal characters');
  const want = digest(`/${token}/${NAME}`);
  const server = http.createServer((req, res) => {
    const send = (status, headers, body = '') => {
      res.writeHead(status, { 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', ...headers });
      res.end(req.method === 'HEAD' ? undefined : body);
    };
    if (req.method !== 'GET' && req.method !== 'HEAD') {
      send(405, { Allow: 'GET, HEAD', 'Content-Type': 'text/plain; charset=utf-8' }, 'Method not allowed\n');
      return;
    }
    const target = (req.url ?? '').split('?')[0];
    if (target === '/health') {
      send(200, { 'Content-Type': 'text/plain; charset=utf-8' }, 'ok\n');
      return;
    }
    if (!crypto.timingSafeEqual(digest(target), want)) {
      send(404, { 'Content-Type': 'text/plain; charset=utf-8' }, 'Not found\n');
      return;
    }
    let body;
    try {
      body = readCalendar(dir);
    } catch (e) {
      process.stderr.write(`the calendar cannot be read: ${e.code ?? e.message}\n`);
      body = null;
    }
    if (!body) {
      send(503, { 'Content-Type': 'text/plain; charset=utf-8', 'Retry-After': '3600' }, 'The calendar is not written yet\n');
      return;
    }
    const etag = `"${crypto.createHash('sha256').update(body).digest('hex').slice(0, 32)}"`;
    if (req.headers['if-none-match'] === etag) {
      res.writeHead(304, { 'Cache-Control': 'private, no-cache', ETag: etag });
      res.end();
      return;
    }
    send(200, { 'Cache-Control': 'private, no-cache', ETag: etag, 'Content-Type': 'text/calendar; charset=utf-8',
      'Content-Disposition': `inline; filename="${NAME}"` }, body);
  });
  server.headersTimeout = 10_000;
  server.requestTimeout = 15_000;
  server.keepAliveTimeout = 5_000;
  return server;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  let server;
  try {
    server = calendarServer({ token: (process.env.HOUSEHOLD_BILLS_CALENDAR_TOKEN ?? '').trim(), dir: process.env.HOUSEHOLD_CALENDAR_DIR || '/calendar' });
  } catch (e) {
    process.stderr.write(`${e.message}: scripts/setup.sh makes it while the bills profile is on\n`);
    process.exit(2);
  }
  server.listen(PORT, '0.0.0.0', () => process.stdout.write(`serving the bills' calendar on ${PORT}\n`));
  process.on('SIGTERM', () => server.close(() => process.exit(0)));
}

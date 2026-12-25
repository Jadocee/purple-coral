// One run at a time. Every command opens both budgets in the same data
// directory, where the API keeps its copy of each as SQLite. Two runs at
// once would write one copy from two processes, and two mirrors would each
// add the rows the other is adding.
//
// Each run is its own container, so a process ID says nothing about another
// run's, and Node has no flock. The lock is a file made with O_EXCL instead,
// whose holder touches it every HEARTBEAT. One untouched for STALE was left
// by a run killed outright (by systemd's time limit, say) and is taken
// over. A takeover writes a token of its own and reads it back after a pause,
// so of two runs that find the same stale lock, only the last to write
// proceeds. A holder that was only held up, as in a paused VM, finds another
// token there at its next touch, and has to end.

import fs from 'node:fs';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import { setTimeout as sleep } from 'node:timers/promises';

const HEARTBEAT = 15_000;
const STALE = 120_000;

/** Raised when the lock stays held for the whole wait, and main.js then exits 75. */
export class LockBusy extends Error {}

/**
 * Takes DIR/household.lock, waiting up to waitMs for a live holder, and keeps
 * it until the process exits.
 * @param {string} dir the data directory
 * @param {{waitMs?: number, staleMs?: number, onWait?: (since: Date) => void, onLost?: () => void}} [options]
 *   onLost: what to do once another run has taken the lock from this one
 * @returns {Promise<() => void>} releases the lock, and is also run at exit
 * @throws {LockBusy}
 */
export async function acquireLock(dir, { waitMs = 300_000, staleMs = STALE, onWait, onLost } = {}) {
  const file = path.join(dir, 'household.lock');
  const token = randomUUID();
  const deadline = Date.now() + waitMs;
  let told = false;
  for (;;) {
    try {
      fs.writeFileSync(file, token, { flag: 'wx', mode: 0o600 });
      break;
    } catch (e) {
      if (e.code !== 'EEXIST') throw e;
    }
    let since;
    try {
      since = fs.statSync(file).mtime;
    } catch (e) {
      if (e.code === 'ENOENT') continue; // released between the two calls
      throw e;
    }
    if (Date.now() - since.getTime() > staleMs) {
      const mine = `${file}.${token}`;
      fs.writeFileSync(mine, token, { mode: 0o600 });
      fs.renameSync(mine, file);
      await sleep(1000);
      if (read(file) === token) break;
      continue;
    }
    if (Date.now() >= deadline) {
      throw new LockBusy(`another run has held ${file} since ${since.toISOString()}; try again once it has finished`);
    }
    if (!told && onWait) onWait(since);
    told = true;
    await sleep(Math.min(2000, staleMs / 4));
  }

  const beat = setInterval(() => {
    const now = new Date();
    let lost;
    try {
      lost = fs.readFileSync(file, 'utf8') !== token;
      if (!lost) fs.utimesSync(file, now, now);
    } catch (e) {
      // Any other failed touch costs nothing until STALE has passed.
      lost = e.code === 'ENOENT';
    }
    if (!lost) return;
    clearInterval(beat);
    onLost?.();
  }, Math.min(HEARTBEAT, staleMs / 4));
  beat.unref();
  const release = () => {
    clearInterval(beat);
    try {
      if (read(file) === token) fs.unlinkSync(file);
    } catch {
      // Gone already, or never ours to remove.
    }
  };
  process.once('exit', release);
  return release;
}

function read(file) {
  try {
    return fs.readFileSync(file, 'utf8');
  } catch {
    return null;
  }
}

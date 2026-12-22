// The files the job leaves in its data directory for the scripts and the
// services beside it: rent.json, bills.json and the bills' calendar.

import fs from 'node:fs';

/**
 * Writes a file whole, then renames it into place, so its reader never meets
 * half of one. A file that already says the same is left as it is.
 * @param {string} file
 * @param {string} text
 * @returns {boolean} whether it was written
 */
export function writeWhole(file, text) {
  try {
    if (fs.readFileSync(file, 'utf8') === text) return false;
  } catch (e) {
    if (e.code !== 'ENOENT') throw e;
  }
  const part = `${file}.part`;
  const fd = fs.openSync(part, 'w', 0o600);
  try {
    fs.writeSync(fd, text);
    fs.fsyncSync(fd);
  } finally {
    fs.closeSync(fd);
  }
  fs.renameSync(part, file);
  return true;
}

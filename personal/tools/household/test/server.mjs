// A throwaway actual-server for the tests, at the version the lock file pins
// the API to, hardened as the stack runs it, on a loopback port of its own.
// Signed in by password: a test server has no Authentik, and a session token
// from a password sign-in is the same kind of token actual-bot's is.

import { execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';

const version = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')).dependencies['@actual-app/api'];

/** The server image the tests use: the stack's own pin, unless overridden. */
export const IMAGE = process.env.HOUSEHOLD_TEST_SERVER_IMAGE || `docker.io/actualbudget/actual-server:${version}`;

/** The engine the tests run containers with: Podman, as every host runs them, or HOUSEHOLD_TEST_ENGINE's. */
export const ENGINE = process.env.HOUSEHOLD_TEST_ENGINE || 'podman';
const PODMAN = ENGINE.split('/').pop() === 'podman';

/** Flags that leave the caller's own IDs on what a container writes to a bind, which rootless Podman maps elsewhere. */
export const OWN_IDS = PODMAN && process.getuid() !== 0 ? ['--userns', 'keep-id'] : [];

const engine = (...args) => execFileSync(ENGINE, args, { encoding: 'utf8' }).trim();

// Every server started and not yet removed, named before it is waited for,
// so that stopServers() reaches one whose startServer() never returned.
const started = new Set();

function remove(name) {
  started.delete(name);
  try {
    engine('rm', '-f', '-v', name);
  } catch {
    // Already gone.
  }
}

/** Removes every server this process started and has not removed. */
export function stopServers() {
  for (const name of started) remove(name);
}

/**
 * fetch, aborted after ten seconds, its JSON body. The abort's timer is an
 * ordinary one, as AbortSignal.timeout()'s is not: while a request is
 * pending it holds the event loop open, so a request that never settles is
 * aborted and tried again rather than letting the loop drain under the hook,
 * which node:test reports by cancelling every test.
 */
async function json(url, init = {}) {
  const abort = new AbortController();
  const timer = setTimeout(() => abort.abort(new Error(`${url} did not answer within ten seconds`)), 10_000);
  try {
    return await (await fetch(url, { ...init, signal: abort.signal })).json();
  } finally {
    clearTimeout(timer);
  }
}

/**
 * Starts the server and signs in.
 * @param {string} prefix the container's name starts with this
 * @param {{dataDir?: string}} options dataDir: a directory of the caller's
 *   that holds the server's /data, as CONFIG_ROOT/actual does on the VM, so
 *   a test can read and write its account database as the host does.
 *   Otherwise /data is a tmpfs
 * @returns {Promise<{name: string, url: string, token: string, stop: () => void}>}
 */
export async function startServer(prefix, { dataDir } = {}) {
  const name = `${prefix}-${process.pid}-${Date.now().toString(36)}`;
  const stop = () => remove(name);
  started.add(name);
  try {
    // Podman refuses a tmpfs's uid= and gid=, and gives it the container's
    // user with U, which Docker does not know. A directory of the caller's
    // is written as the caller.
    const data = dataDir
      ? ['--user', `${process.getuid()}:${process.getgid()}`, ...OWN_IDS, '-v', `${dataDir}:/data`]
      : ['--user', '1001:1001', '--tmpfs', PODMAN ? '/data:rw,U,mode=0700' : '/data:rw,uid=1001,gid=1001,mode=0700'];
    engine('run', '-d', '--name', name, ...data, '--read-only', '--cap-drop', 'ALL',
      '--security-opt', 'no-new-privileges:true', '-e', 'ACTUAL_HOSTNAME=0.0.0.0',
      '-p', '127.0.0.1::5006', IMAGE);
    const port = engine('port', name, '5006/tcp').split('\n')[0].split(':').pop();
    const url = `http://127.0.0.1:${port}`;
    // A busy machine has taken more than a minute.
    const deadline = Date.now() + 180_000;
    for (;;) {
      try {
        if ((await json(`${url}/health`)).status === 'UP') break;
      } catch {
        // Not listening yet.
      }
      if (Date.now() > deadline) throw new Error(`${name} did not report UP within three minutes`);
      await sleep(500);
    }
    const body = await json(`${url}/account/bootstrap`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ password: randomBytes(18).toString('base64url') }),
    });
    if (body.status !== 'ok') throw new Error(`bootstrap refused: ${JSON.stringify(body)}`);
    return { name, url, token: body.data.token, stop };
  } catch (e) {
    stop();
    throw e;
  }
}

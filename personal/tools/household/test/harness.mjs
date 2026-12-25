// What the suites that need a server share: the throwaway actual-server
// (server.mjs) and a work directory, both gone again however the run ends,
// the job and up-fetch run as the stack runs them, and a wait for the
// server's rate limit. node --test gives each suite a process of its own, so
// there is one of each here.
//
//   npm test                                     the job from src/, with node,
//                                                and up-fetch from its build
//   HOUSEHOLD_TEST_IMAGE=personal-household:26.12.0 npm test
//                                                the job in its built image
//   HOUSEHOLD_TEST_UP_FETCH_IMAGE=personal-up-fetch:<tag> npm test
//                                                up-fetch in its built image

import { execFileSync, spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import api from '@actual-app/api';
import { quietConsole } from '../src/log.js';
import { ENGINE, OWN_IDS, startServer, stopServers } from './server.mjs';

const beside = (...p) => path.resolve(path.dirname(fileURLToPath(import.meta.url)), ...p);
const MAIN = beside('..', 'src', 'main.js');
const CONFIG = beside('..', '..', '..', 'config', 'static', 'household');
const FETCH = process.env.HOUSEHOLD_TEST_UP_FETCH || beside('..', '..', 'up-fetch', 'target', 'release', 'up-fetch');
const FETCH_IMAGE = process.env.HOUSEHOLD_TEST_UP_FETCH_IMAGE || '';
/** The job's built image, or nothing while it runs from src/. */
export const IMAGE = process.env.HOUSEHOLD_TEST_IMAGE || '';

/** n days ago, local time, as Actual writes dates. */
export function day(n) {
  const d = new Date();
  d.setDate(d.getDate() - n);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

/** The server and the work directory, from begin() on. */
export let server;
export let work;
const endings = [];

/** Has stop() run once the tests end or are interrupted, for what a suite starts itself. */
export function atEnd(stop) {
  endings.push(stop);
}

function end() {
  for (const stop of endings.splice(0)) {
    try {
      stop();
    } catch {
      // Already gone.
    }
  }
  stopServers();
  if (work) fs.rmSync(work, { recursive: true, force: true });
}

// Ctrl-C reaches every process of the run, and a suite's own, unlike
// node --test's, has no handler for it: it would end where it stood, after()
// never run and its server left running. On SIGINT or SIGTERM everything goes
// first, and the process then ends by that signal. Set as this file loads,
// before before() starts the server, and kept until then: node --test
// answers the same signal by sending this process SIGTERM, which would
// otherwise end it halfway through. node --test also exits at once, and the
// next report this process writes it fails on a pipe no one reads. Unheeded,
// that failure ends the process first.
function onSignal(signal) {
  end();
  process.off('SIGINT', onSignal).off('SIGTERM', onSignal);
  process.kill(process.pid, signal);
}
process.on('SIGINT', onSignal).on('SIGTERM', onSignal);
for (const stream of [process.stdout, process.stderr]) stream.on('error', () => {});

/**
 * Makes the work directory and starts the server: job is the job's data
 * directory, with the feeds folder host-prep.sh makes in it, and harness the
 * suite's own copy of the budgets.
 * @param {string} suite what the container and the directory are named for
 * @param {{ownData?: boolean}} [options] ownData: the server keeps its /data in the work
 *   directory's actual, where a suite reads and writes its account database as the host does
 * @returns {Promise<Record<string, string>>} what every run of the job is given
 */
export async function begin(suite, { ownData = false } = {}) {
  quietConsole(false);
  work = fs.mkdtempSync(path.join(os.tmpdir(), `${suite}-`));
  for (const d of ['actual', 'job', 'harness']) fs.mkdirSync(path.join(work, d));
  fs.mkdirSync(path.join(work, 'job', 'feeds'), { mode: 0o750 });
  server = await startServer(process.env.HOUSEHOLD_TEST_PREFIX || suite, ownData ? { dataDir: path.join(work, 'actual') } : {});
  return {
    ACTUAL_SERVER_URL: server.url,
    HOUSEHOLD_TOKEN: server.token,
    HOUSEHOLD_DATA_DIR: path.join(work, 'job'),
    HOUSEHOLD_CONFIG_DIR: CONFIG,
  };
}

/** The API signed in to the server, for the suite's own part. */
export const openApi = (sessionToken = server.token) => api.init({ serverURL: server.url, dataDir: path.join(work, 'harness'), sessionToken });

/**
 * For after(): the server goes whatever became of before() and of the API. A
 * shutdown that never settles is given up after a minute, and stopServers()
 * also reaches a server whose startServer() never returned.
 */
export async function finish() {
  let timer;
  try {
    await Promise.race([api.shutdown(), new Promise((resolve) => { timer = setTimeout(resolve, 60_000); })]);
  } catch {
    // Never opened: a step failed first.
  } finally {
    clearTimeout(timer);
    end();
  }
}

/** Runs a command, given input if any, and resolves to its exit code and everything it printed. */
export function run(command, argv, env, input) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, argv, { env, stdio: [input === undefined ? 'ignore' : 'pipe', 'pipe', 'pipe'] });
    let out = '';
    child.stdout.on('data', (d) => { out += d; });
    child.stderr.on('data', (d) => { out += d; });
    child.on('error', reject);
    child.on('close', (code) => resolve({ code, out }));
    child.stdin?.end(input);
  });
}

/** The flags the stack runs both under. */
export const contained = [...OWN_IDS, '--user', `${process.getuid()}:${process.getgid()}`, '--read-only', '--tmpfs', '/tmp',
  '--cap-drop', 'ALL', '--security-opt', 'no-new-privileges:true', '--init'];

// Values reach the engine through its environment, never argv.
const inImage = (image, flags, args, vars) => run(ENGINE,
  ['run', '--rm', ...contained, ...flags, ...Object.keys(vars).flatMap((k) => ['-e', k]), image, ...args], { ...process.env, ...vars });

/** Runs the job, its environment begin()'s and the suite's. */
export function runJob(args, vars) {
  if (!IMAGE) return run(process.execPath, [MAIN, ...args], { ...process.env, ...vars });
  // As the stack runs it, sharing the server's network namespace instead of
  // personal_apps.
  return inImage(IMAGE, ['--network', `container:${server.name}`, '-v', `${vars.HOUSEHOLD_DATA_DIR}:/data`, '-v', `${CONFIG}:/config:ro`], args,
    { ...vars, ACTUAL_SERVER_URL: 'http://127.0.0.1:5006', HOUSEHOLD_DATA_DIR: '/data', HOUSEHOLD_CONFIG_DIR: '/config' });
}

/**
 * Runs up-fetch with what the stack gives it alone: no Actual URL, token or
 * password reaches it. From its build, its environment is that and PATH. In
 * the image, it is the values named with -e.
 */
export function runUpFetch(vars) {
  if (!FETCH_IMAGE) return run(FETCH, [], { PATH: process.env.PATH, ...vars });
  // On the host's network, where the stand-in listens, for personal_direct.
  return inImage(FETCH_IMAGE, ['--network', 'host', '-v', `${vars.HOUSEHOLD_FEEDS_DIR}:/feeds`], [], { ...vars, HOUSEHOLD_FEEDS_DIR: '/feeds' });
}

/** Fails a suite that needs up-fetch before it starts, where there is none. */
export function needUpFetch() {
  if (FETCH_IMAGE || fs.existsSync(FETCH)) return;
  throw new Error(`${FETCH} is missing: run cargo build --release in tools/up-fetch, or name a build with HOUSEHOLD_TEST_UP_FETCH`);
}

/** The feed files waiting for the job, for A, B or J, oldest first. */
export function feedFiles(key) {
  try {
    return fs.readdirSync(path.join(work, 'job', 'feeds', key)).filter((f) => /^up-.*\.json$/.test(f)).sort();
  } catch {
    return [];
  }
}

/**
 * Waits, if need be, for the server to allow the requests a step makes.
 * actual-server allows one address 500 requests a minute (26.12.0), and says
 * how many are left in every answer. The harness and the job run from source
 * are one address, and a few steps use most of a minute's. The job in its
 * image shares the server's network namespace, so its requests come from that
 * namespace's loopback, another address, asked from inside it: unwatched, it
 * ran out of requests there on 2026-12-02, and three steps failed.
 */
export async function headroom(requests) {
  const r = await fetch(`${server.url}/health`);
  await r.arrayBuffer();
  const counts = [[r.headers.get('ratelimit-remaining'), r.headers.get('ratelimit-reset')]];
  if (IMAGE) counts.push(execFileSync(ENGINE, ['exec', server.name, 'node', '-e', ASK_LOOPBACK], { encoding: 'utf8' }).trim().split(' '));
  const wait = Math.max(0, ...counts.filter(([left]) => Number(left) < requests).map(([, reset]) => Number(reset) + 1));
  if (wait) await sleep(wait * 1000);
}

/** What headroom() runs inside the server's container: its loopback's count and reset, in seconds. */
const ASK_LOOPBACK = `fetch('http://127.0.0.1:5006/health').then(async (a) => {
  await a.arrayBuffer();
  console.log(a.headers.get('ratelimit-remaining'), a.headers.get('ratelimit-reset'));
});`;

/**
 * Applies the client's own base-path rewrite once, for the path the image
 * serves under, and proves that a start would then write nothing.
 *
 * Usage: node bake-base-path.mjs <client directory>
 */
import { readdirSync, readFileSync, rmSync } from 'node:fs';
import path from 'node:path';

const client = process.argv[2];
const dist = path.join(client, '.next');
const rewriter = await import(path.join(client, 'scripts', 'rewriteBuildBasePath.mjs'));
const { BASE_PATH_PLACEHOLDER, getConfiguredBasePath, rewriteBuildBasePath } = rewriter;
const basePath = getConfiguredBasePath();

if (typeof BASE_PATH_PLACEHOLDER !== 'string' || !BASE_PATH_PLACEHOLDER) {
  throw new Error('the client no longer exports BASE_PATH_PLACEHOLDER: is this the release it was written for?');
}
if (rewriteBuildBasePath(dist, basePath) !== true) {
  throw new Error(`the client's build at ${dist} was not rewritten for "${basePath || '/'}"`);
}
rmSync(path.join(dist, 'abs-base-path-snapshot'), { recursive: true, force: true });
if (rewriteBuildBasePath(dist, basePath) !== false) {
  throw new Error(`a start would rewrite ${dist} again for "${basePath || '/'}"`);
}

const SKIPPED = new Set(['cache', 'standalone']);
const TEXT = new Set(['.js', '.cjs', '.mjs', '.json', '.html', '.rsc', '.txt', '.css']);
const left = [];
const walk = (dir, top) => {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      if (!(top && SKIPPED.has(entry.name))) walk(full, false);
    } else if (entry.isFile() && TEXT.has(path.extname(entry.name)) && readFileSync(full, 'utf8').includes(BASE_PATH_PLACEHOLDER)) {
      left.push(path.relative(dist, full));
    }
  }
};
walk(dist, true);
if (left.length) {
  throw new Error(`the placeholder ${BASE_PATH_PLACEHOLDER} is still in ${left.length} file(s), first ${left[0]}`);
}
console.log(`the client's build serves under "${basePath || '/'}", and a start writes nothing to it`);

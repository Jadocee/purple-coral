import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const dist = process.argv[2];
const call =
  /let ([\w$]+)=([\w$]+)\(([\w$]+),([\w$]+)\);if\(`error`in \1\)return ([\w$]+)\(([\w$]+),([\w$]+)\(\1\.format,\.\.\.\1\.error\)\);/g;
const found = [];
for (const name of readdirSync(dist).filter((n) => n.endsWith(".mjs"))) {
  const text = readFileSync(join(dist, name), "utf8");
  for (const match of text.matchAll(call)) found.push({ name, text, match });
}
if (found.length !== 1) {
  console.error(`expected one call of Subsonic's authentication in ${dist}, found ${found.length}`);
  process.exit(1);
}
const [{ name, text, match }] = found;
const [whole, outcome, check, params, method, reply, context, failed] = match;
const start = text.indexOf(`function ${check}(`);
const body = start < 0 ? "" : text.slice(start, text.indexOf("function ", start + 9));
for (const need of [
  "[40,`Wrong username or password`]",
  "[41,`Token authentication failed`",
  "[44,`Invalid API key`",
  "{format:",
]) {
  if (!body.includes(need)) {
    console.error(`${check} in ${name} is not Subsonic's authentication: it lacks ${need}`);
    process.exit(1);
  }
}
if (!text.includes("basePath(`/rest`)")) {
  console.error(`${name} does not route /rest`);
  process.exit(1);
}
const guarded =
  `let ${outcome}=__estateGuardSubsonic(${context},()=>${check}(${params},${method}));` +
  `if(${outcome} instanceof Response)return ${outcome};` +
  `if(\`error\`in ${outcome})return ${reply}(${context},${failed}(${outcome}.format,...${outcome}.error));`;
writeFileSync(
  join(dist, name),
  `import{guardSubsonic as __estateGuardSubsonic}from"./estate-subsonic-guard.mjs";` +
    text.replace(whole, () => guarded),
);
console.log(`${name}: Subsonic's authentication now passes through estate-subsonic-guard.mjs`);

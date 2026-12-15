// Gera extension/dist/{manifest.json,background.js,content.js}.
// O projeto Xcode referencia exatamente esses três arquivos: não crie outros em dist/.
import * as esbuild from "esbuild";
import { copyFileSync, mkdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = dirname(fileURLToPath(import.meta.url));
const dist = join(root, "dist");
const watch = process.argv.includes("--watch");

mkdirSync(dist, { recursive: true });
copyFileSync(join(root, "manifest.json"), join(dist, "manifest.json"));

const options: esbuild.BuildOptions = {
  entryPoints: [join(root, "src/background.ts"), join(root, "src/content.ts")],
  outdir: dist,
  bundle: true,
  format: "iife",
  target: "safari16",
  loader: { ".css": "text" },
  logLevel: "info",
};

if (watch) {
  const ctx = await esbuild.context(options);
  await ctx.watch();
} else {
  await esbuild.build(options);
}

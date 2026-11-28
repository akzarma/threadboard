import { cp, mkdir, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

const root = path.dirname(fileURLToPath(import.meta.url));
const output = path.join(root, "dist");
const siteUrl = (
  process.env.SITE_URL || "https://threadboard-mac.vercel.app"
).replace(/\/$/, "");
const repositoryUrl = "https://github.com/akzarma/threadboard";
if (new URL(siteUrl).protocol !== "https:")
  throw new Error("SITE_URL must use HTTPS");
const preview = process.env.VERCEL_ENV === "preview";
const transform = (content) =>
  content
    .replaceAll("__SITE_URL__", siteUrl)
    .replaceAll("__REPO_URL__", repositoryUrl)
    .replace(
      'content="index, follow, max-image-preview:large"',
      preview
        ? 'content="noindex, follow"'
        : 'content="index, follow, max-image-preview:large"',
    );

await rm(output, { recursive: true, force: true });
await mkdir(output, { recursive: true });
for (const filename of ["index.html", "style.css", "app.js"]) {
  await writeFile(
    path.join(output, filename),
    transform(await readFile(path.join(root, filename), "utf8")),
  );
}
for (const entry of await readdir(path.join(root, "public"), {
  withFileTypes: true,
})) {
  const source = path.join(root, "public", entry.name);
  const destination = path.join(output, entry.name);
  if (entry.isFile() && /\.(html|txt|svg|xml)$/.test(entry.name))
    await writeFile(destination, transform(await readFile(source, "utf8")));
  else await cp(source, destination, { recursive: true });
}
const urls = ["/", "/guide", "/privacy"];
await writeFile(
  path.join(output, "sitemap.xml"),
  '<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n' +
    urls
      .map((route) => `  <url><loc>${siteUrl}${route}</loc></url>`)
      .join("\n") +
    "\n</urlset>\n",
);
await writeFile(
  path.join(output, "robots.txt"),
  `User-agent: *\n${preview ? "Disallow: /" : "Allow: /"}\n\nSitemap: ${siteUrl}/sitemap.xml\n`,
);
console.log(
  `Built static Threadboard site for ${siteUrl}; no account data or runtime backend.`,
);

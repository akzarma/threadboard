# Threadboard product site

Static HTML, CSS and JavaScript. No accounts, analytics, cookies, AI calls,
backend or npm dependencies. Every demo chat, folder and usage figure is invented.
Demo state stays in page memory and is discarded on reload.

```sh
node website/build.mjs
```

Output: `website/dist/`. `SITE_URL` can override the production canonical origin;
it must be an HTTPS URL. The build generates `sitemap.xml` and `robots.txt`,
substitutes canonical/social/structured-data URLs, and sets preview builds to
noindex. `llms.txt` provides factual, human-readable project context, not a
promise of search-engine or AI-answer visibility.

The site includes an accessible interactive board with fictional provider and
location filters, debounced search, desktop drag/drop, select-based card moves,
Done/Clear/Undo, reset and a simulated running-to-review transition. No real
session reader is used in the website.

## Vercel

Use a **personal Hobby workspace**, not an employer/team project. Deploy this
directory only, or connect GitHub with `website` as the project's root directory.
The project requires no environment secrets. Never commit `.vercel/`.

```sh
cd website
vercel --prod --scope YOUR_PERSONAL_SCOPE
```

Configure `SITE_URL` for the final production domain if it differs from the
default. Keep the GitHub repository's About link and README in sync. The primary
Get started — free buttons link to GitHub source installation, not an unsigned
DMG or a paid download. The demo is an illustration of the workflow, not a
pixel-identical screenshot or a claim that all provider integrations work in a
browser. Crawlers can index the static product copy without running JavaScript.

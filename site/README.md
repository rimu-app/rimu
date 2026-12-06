# Rimu website

The site at <https://rimu.email>: the home page, Features, Privacy and Terms.
It is plain static files, with no build step and no JavaScript. The design is
the Figma page "Website" in the app's design file.

```
public/            what is published, as it is
  index.html       home
  features/        /features/
  privacy/         /privacy/  (the privacy policy Google's OAuth review reads)
  terms/           /terms/
  css/site.css     the one stylesheet (colours are the app's Rimu Light theme)
  assets/          the icon, the mark, icons and app pictures exported from Figma
  _headers         security headers for Cloudflare Pages
tests/             Playwright tests
scripts/serve.js   local preview server
scripts/check-launch.js   lists links that still have no address
```

The navigation and the footer are repeated in each page; change them in all
four (the tests check that every page has them).

## Preview

```bash
node scripts/serve.js
```

Then open <http://127.0.0.1:8788/>.

## Tests

```bash
npm install
```

```bash
npm test
```

The tests load every page at a desktop and a phone width and check that it
loads without errors, asks no other host for anything, has the shared
navigation and footer, fits the viewport, and that every link inside the site
works. They also check that the privacy policy still says what the Google
review asks for (what is accessed, how it is used, stored and shared, and the
Limited Use statement). Playwright needs its Chromium once:
`npx playwright install chromium`.

## Before going live

```bash
npm run check:launch
```

lists the links that have no address yet (marked `data-launch` in the HTML):

- `download`: the "Download for macOS" button, once there is a notarized build.
- `repository`: the GitHub links, once the repository is public.

The contact address in Privacy and Terms is `hello@rimu.email`; it has to
exist before the pages are published.

## Publishing (Cloudflare Pages)

The project publishes the `site/public` folder as it is.

- With the repository connected to Cloudflare Pages: framework preset "None",
  no build command, build output directory `site/public`.
- Or by hand: `npx wrangler pages deploy site/public --project-name <name>`.

Then add `rimu.email` under the project's Custom domains. For the Google
OAuth review the domain also has to be verified in Google Search Console
(a DNS TXT record), and the consent screen's home page and privacy policy
links are `https://rimu.email/` and `https://rimu.email/privacy/`.

## Changing the pictures

The app pictures are exported from the Figma frames on the "Website" page at
twice their size (the app window at 1.6 times, cropped to the window). When
the app's look changes, export them again under the same names.

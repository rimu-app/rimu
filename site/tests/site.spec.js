// End-to-end checks of the four pages: they load without errors or requests
// to other hosts, share one navigation and footer, link to each other, fit
// the viewport, and the privacy policy says what Google's review asks for.
const { test, expect } = require('@playwright/test');

/** Every page of the site: its path and its main heading. */
const PAGES = [
  { path: '/', heading: 'Mail, quietly.' },
  { path: '/features/', heading: 'Features' },
  { path: '/privacy/', heading: 'Privacy' },
  { path: '/terms/', heading: 'Terms of use' },
];

/** The sentence Google's Limited Use policy asks apps to state. */
const LIMITED_USE = /information received from Google APIs .* Google API Services User Data Policy, including the Limited Use requirements/;

for (const { path, heading } of PAGES) {
  test.describe(`page ${path}`, () => {
    test('loads cleanly and stays on its own host', async ({ page, baseURL }) => {
      const problems = [];
      const foreign = [];
      page.on('console', (message) => {
        if (message.type() === 'error') problems.push(message.text());
      });
      page.on('pageerror', (error) => problems.push(String(error)));
      page.on('requestfailed', (request) => problems.push(`failed: ${request.url()}`));
      page.on('request', (request) => {
        if (!request.url().startsWith(baseURL) && !request.url().startsWith('data:')) foreign.push(request.url());
      });
      page.on('response', (response) => {
        if (response.status() >= 400) problems.push(`${response.status()}: ${response.url()}`);
      });

      const response = await page.goto(path, { waitUntil: 'networkidle' });
      expect(response.status()).toBe(200);
      await expect(page.getByRole('heading', { level: 1 })).toHaveText(heading);
      expect(problems).toEqual([]);
      expect(foreign, 'the site loads nothing from other hosts').toEqual([]);
    });

    test('has the shared navigation and footer', async ({ page }) => {
      await page.goto(path);
      const nav = page.getByRole('navigation', { name: 'Main' });
      await expect(nav.getByRole('link', { name: 'Rimu' })).toHaveAttribute('href', '/');
      await expect(nav.getByRole('link', { name: 'Features' })).toHaveAttribute('href', '/features/');
      const footer = page.getByRole('contentinfo');
      await expect(footer.getByRole('link', { name: 'Privacy' })).toHaveAttribute('href', '/privacy/');
      await expect(footer.getByRole('link', { name: 'Terms' })).toHaveAttribute('href', '/terms/');
      await expect(footer).toContainText('© 2026');
      await expect(footer).toContainText(LIMITED_USE);
    });

    test('every image loads and has a text alternative', async ({ page }) => {
      await page.goto(path, { waitUntil: 'networkidle' });
      const images = page.locator('img');
      const count = await images.count();
      expect(count).toBeGreaterThan(0);
      for (let index = 0; index < count; index += 1) {
        const image = images.nth(index);
        await image.scrollIntoViewIfNeeded();
        await expect.poll(() => image.evaluate((node) => node.complete && node.naturalWidth > 0)).toBe(true);
        expect(await image.getAttribute('alt'), 'alt is present (empty for decoration)').not.toBeNull();
      }
    });

    test('does not scroll sideways', async ({ page }) => {
      await page.goto(path, { waitUntil: 'networkidle' });
      const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
      expect(overflow).toBeLessThanOrEqual(0);
    });

    test('links inside the site lead to pages that exist', async ({ page, request }) => {
      await page.goto(path);
      const hrefs = await page.locator('a[href^="/"]').evaluateAll((links) => [...new Set(links.map((a) => a.getAttribute('href')))]);
      expect(hrefs.length).toBeGreaterThan(0);
      for (const href of hrefs) {
        const reply = await request.get(href);
        expect(reply.status(), href).toBe(200);
      }
    });
  });
}

test('the home page describes the app and leads to the policy and terms', async ({ page }) => {
  await page.goto('/');
  await expect(page.locator('.subhead')).toContainText('mail client');
  await expect(page.getByRole('link', { name: 'Download for macOS' })).toBeVisible();
  await expect(page.locator('.feature')).toHaveCount(4);

  await page.getByRole('contentinfo').getByRole('link', { name: 'Privacy' }).click();
  await expect(page).toHaveURL(/\/privacy\/$/);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Privacy');

  await page.getByRole('contentinfo').getByRole('link', { name: 'Terms' }).click();
  await expect(page).toHaveURL(/\/terms\/$/);
});

test('the features page shows five rows and six more items', async ({ page }) => {
  await page.goto('/features/');
  await expect(page.locator('.row')).toHaveCount(5);
  await expect(page.locator('.more-grid li')).toHaveCount(6);
  await expect(page.getByRole('navigation', { name: 'Main' }).getByRole('link', { name: 'Features' })).toHaveAttribute('aria-current', 'page');
});

test('the privacy policy covers what the Google review asks for', async ({ page }) => {
  await page.goto('/privacy/');
  const article = page.locator('article');
  for (const title of ['What Rimu stores', 'Google user data', 'What leaves your Mac', 'Keeping and deleting', 'Security', 'Changes and contact']) {
    await expect(article.getByRole('heading', { level: 2, name: title })).toBeVisible();
  }
  const google = page.locator('#google');
  await expect(google).toContainText('https://mail.google.com/');
  for (const label of ['Access:', 'Use:', 'Storage:', 'Sharing:']) {
    await expect(google).toContainText(label);
  }
  await expect(google).toContainText('not used for advertising or to train AI models');
  await expect(google).toContainText(/use and transfer of information received from Google APIs to any other app will adhere to the Google API Services User Data Policy, including the Limited Use requirements/);
  await expect(article).toContainText('no analytics, crash reporting, advertising or telemetry');
  await expect(article.locator('a[href^="mailto:"]')).toHaveCount(1);
  await expect(article).toContainText('Last updated');
});

test('the terms name the license and point to the policy', async ({ page }) => {
  await page.goto('/terms/');
  const article = page.locator('article');
  await expect(article).toContainText('MIT License');
  await expect(article).toContainText('without warranty of any kind');
  await article.getByRole('link', { name: 'Privacy policy' }).click();
  await expect(page).toHaveURL(/\/privacy\/$/);
});

test('on a phone the navigation keeps one link and the rest are in the footer', async ({ page }, testInfo) => {
  test.skip(testInfo.project.name !== 'phone', 'phone layout only');
  await page.goto('/');
  const nav = page.getByRole('navigation', { name: 'Main' });
  await expect(nav.getByRole('link', { name: 'Features' })).toBeVisible();
  await expect(nav.getByRole('link', { name: 'Privacy' })).toBeHidden();
  await expect(page.getByRole('contentinfo').getByRole('link', { name: 'Privacy' })).toBeVisible();
});

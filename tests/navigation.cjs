// Optional browser check. Run against the full example dataset.
const assert = require('node:assert/strict');
const { chromium } = require('playwright-core');

async function checkNavigation() {
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM || '/usr/bin/chromium' });
  try {
    const page = await browser.newPage({ colorScheme: 'light' });
    await page.goto(process.env.ATLAS_URL || 'http://127.0.0.1:3839/');
    await page.waitForSelector('#map canvas');
    await page.keyboard.press('Tab');
    await page.keyboard.press('Enter');
    assert.equal(await page.evaluate(() => document.activeElement.id), 'content');
    await page.locator('#mode').focus();
    await page.keyboard.press('Space');
    await page.locator('nav a[href="#compare"]').focus();
    await page.keyboard.press('Enter');
    await page.waitForSelector('#comparison img');
    assert.equal(await page.evaluate(() => document.activeElement.tagName), 'H1');
    await page.reload();
    await page.waitForSelector('#comparison img');
    assert.equal(await page.locator('html').getAttribute('data-bs-theme'), 'dark');
  } finally {
    await browser.close();
  }
}

checkNavigation().catch(error => {
  console.error(error);
  process.exitCode = 1;
});

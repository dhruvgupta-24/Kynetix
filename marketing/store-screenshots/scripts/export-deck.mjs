// Export the current deck the way a person would: open the editor, press
// "Export bundle", keep the zip. Needs the editor running (`next dev`).
//
//   node scripts/export-deck.mjs [url] [out.zip]
//   default url http://localhost:3123, default out ../../docs/store/export.zip
import { mkdirSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';

const here = dirname(fileURLToPath(import.meta.url));
const url = process.argv[2] ?? 'http://localhost:3123';
const out = resolve(here, process.argv[3] ?? '../../../docs/store/export.zip');
mkdirSync(dirname(out), { recursive: true });

const browser = await chromium.launch({ channel: 'chrome' });
try {
  const page = await browser.newPage({ viewport: { width: 1600, height: 1000 }, acceptDownloads: true });
  page.on('pageerror', (e) => console.error('[page]', e.message));
  await page.goto(url, { waitUntil: 'networkidle' });
  const exportButton = page.getByRole('button', { name: /Export bundle/ });
  await exportButton.waitFor({ timeout: 60000 });
  await page.waitForTimeout(2500); // fonts and screenshots settle
  const [download] = await Promise.all([page.waitForEvent('download', { timeout: 300000 }), exportButton.click()]);
  await download.saveAs(out);
  console.log('saved', out, download.suggestedFilename());
} finally {
  await browser.close();
}

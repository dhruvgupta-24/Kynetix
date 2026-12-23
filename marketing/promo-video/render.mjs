// Renders index.html to an MP4, frame by frame, with the music.
//
//   node render.mjs                 full film  -> out/kynetix-promo.mp4
//   node render.mjs --from 12 --to 18 --fps 20 --out out/preview.mp4
//
// index.html exposes window.FILM = { duration, ready: Promise, frame(t) }.
// frame(t) must put the page exactly at time t (no running animations) and
// resolve once every video has seeked, so each frame is deterministic.
// Clips are read from CLIPS_DIR (default ../../../Kynetix-play-upload/video/clips).
import { spawn } from 'node:child_process';
import { mkdirSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { chromium } from '../store-screenshots/node_modules/playwright/index.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const arg = (name, fallback) => {
  const i = process.argv.indexOf(`--${name}`);
  return i > 0 ? process.argv[i + 1] : fallback;
};
const W = 2560, H = 1440;
const fps = Number(arg('fps', 60));
const out = resolve(here, arg('out', 'out/kynetix-promo.mp4'));
const music = resolve(here, arg('music', '../../../Kynetix-play-upload/video/kynetix-music-original.wav'));
const clips = resolve(here, process.env.CLIPS_DIR ?? '../../../Kynetix-play-upload/video/clips');
mkdirSync(dirname(out), { recursive: true });

const browser = await chromium.launch({
  channel: 'chrome',
  args: ['--allow-file-access-from-files', '--autoplay-policy=no-user-gesture-required', '--hide-scrollbars'],
});
try {
  const page = await browser.newPage({ viewport: { width: W, height: H }, deviceScaleFactor: 1 });
  page.on('console', (m) => { if (m.type() === 'error') console.error('[page]', m.text()); });
  // The page loads only the clips between from and to (stills: the times asked for).
  const wanted = arg('stills', null)?.split(',').map(Number);
  const span = wanted ? [Math.min(...wanted), Math.max(...wanted)] : [Number(arg('from', 0)), Number(arg('to', 1e6))];
  const url = pathToFileURL(resolve(here, 'index.html')).href + '?clips=' + encodeURIComponent(pathToFileURL(clips).href)
    + `&from=${span[0]}&to=${span[1]}`;
  await page.goto(url);
  await page.evaluate(() => window.FILM.ready);
  const duration = await page.evaluate(() => window.FILM.duration);
  // --stills 7.5,14,20 writes one PNG per time into out/stills/ and stops.
  const stills = arg('stills', null);
  if (stills) {
    mkdirSync(resolve(here, 'out/stills'), { recursive: true });
    for (const t of stills.split(',').map(Number)) {
      await page.evaluate((tt) => window.FILM.frame(tt), t);
      await page.screenshot({ path: resolve(here, `out/stills/t${t.toFixed(2)}.png`) });
    }
    console.log('stills written');
    await browser.close();
    process.exit(0);
  }
  const from = Number(arg('from', 0)), to = Math.min(Number(arg('to', duration)), duration);
  const frames = Math.round((to - from) * fps);
  const fade = 2.4;

  const ffArgs = ['-y', '-loglevel', 'error', '-f', 'image2pipe', '-framerate', String(fps), '-c:v', 'mjpeg', '-i', '-'];
  if (from === 0 && to === duration) {
    ffArgs.push('-i', music, '-filter_complex',
      `[1:a]atrim=0:${duration},asetpts=PTS-STARTPTS,afade=t=out:st=${(duration - fade).toFixed(3)}:d=${fade}[a]`,
      '-map', '0:v', '-map', '[a]', '-c:a', 'aac', '-b:a', '256k');
  }
  ffArgs.push('-c:v', 'libx264', '-preset', 'slow', '-crf', '15', '-pix_fmt', 'yuv420p',
    '-profile:v', 'high', '-r', String(fps), '-movflags', '+faststart', out);
  const ff = spawn('ffmpeg', ffArgs, { stdio: ['pipe', 'inherit', 'inherit'] });
  const done = new Promise((r, j) => ff.on('close', (c) => (c === 0 ? r() : j(new Error(`ffmpeg exited ${c}`)))));

  const cdp = await page.context().newCDPSession(page);
  const started = Date.now();
  for (let f = 0; f < frames; f++) {
    const t = from + f / fps;
    await page.evaluate((tt) => window.FILM.frame(tt), t);
    const { data } = await cdp.send('Page.captureScreenshot', { format: 'jpeg', quality: 94 });
    if (!ff.stdin.write(Buffer.from(data, 'base64'))) await new Promise((r) => ff.stdin.once('drain', r));
    if (f % (fps * 2) === 0) {
      const per = (Date.now() - started) / (f + 1);
      process.stdout.write(`\r${t.toFixed(1)}s / ${to.toFixed(1)}s  ~${Math.round(((frames - f) * per) / 1000)}s left   `);
    }
  }
  ff.stdin.end();
  await done;
  console.log(`\nwrote ${out}`);
} finally {
  await browser.close();
}

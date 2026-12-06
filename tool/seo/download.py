"""/download/: Google Play link and signed Android APKs, read from site/version.json at build time (and refreshed at runtime by site.js)."""
import json, re, html
import qrcode
from page import SITE, URL

e = html.escape
V = json.loads((SITE / "version.json").read_text(encoding="utf-8"))


def undash(t):
    """Em and en dashes become a comma (or a hyphen between numbers), so release notes never break the no-dash rule."""
    t = re.sub(r"(\d)[\u2013\u2014](\d)", r"\1-\2", t)
    return re.sub(r"\s*[\u2013\u2014]\s*", ", ", t)


PLAY_URL = "https://play.google.com/store/apps/details?id=com.kynetix.app"
LATEST = "https://github.com/dhruvgupta-24/Kynetix/releases/latest"
MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]


def nice_date(d):
    y, m, dd = d.split("-")
    return f"{int(dd)} {MONTHS[int(m) - 1]} {y}"


def qr_svg(text):
    q = qrcode.QRCode(border=2, error_correction=qrcode.constants.ERROR_CORRECT_M)
    q.add_data(text)
    q.make(fit=True)
    m = q.get_matrix()
    n = len(m)
    d = "".join(f"M{x},{y}h1v1h-1z" for y, row in enumerate(m) for x, v in enumerate(row) if v)
    return (f'<svg class="qr" viewBox="0 0 {n} {n}" role="img" aria-label="QR code that opens {e(text)}" shape-rendering="crispEdges">'
            f'<rect width="{n}" height="{n}" fill="#F2F1EC"/><path d="{d}" fill="#0B0B0C"/></svg>')


def main_html():
    v = V
    sha = v["sha256"]
    size = v["size"]
    # The site bans em and en dashes in visible text; release notes are written by hand, so soften any here.
    notes = "".join(f"<li>{e(undash(n))}</li>" for n in v["notes"])
    return f'''<main id="main">
<div class="wrap">
<header class="legal-head dl-head">
<div class="dl-top">
<div class="dl-copy">
<h1 class="shear">Download Kynetix</h1>
<p>Available now on Google Play for Android 8.0+. Free, zero ads, and built in India. Prefer sideloading directly without Google Play? Use the signed APK below.</p>
<div class="dl-cta" data-version-root>
<a class="dl-btn" href="{PLAY_URL}" rel="noopener" data-magnetic><svg class="b-ico" viewBox="0 0 26 26" aria-hidden="true" focusable="false"><path d="M6 3.8v18.4c0 .8.9 1.3 1.6.9l15.2-9.2c.7-.4.7-1.4 0-1.8L7.6 2.9C6.9 2.5 6 3 6 3.8Z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/></svg><span><b>Get it on Google Play</b><small>Android 8.0+, Free, zero ads</small></span></a>
<p class="dl-alt"><a href="{e(v["apk"])}" data-v-href="apk" rel="noopener"><span>Direct APK (arm64, <span data-v="size.arm64">{e(size["arm64"])}</span>)</span></a> · <a href="{e(v["apkV7"])}" data-v-href="apkV7" rel="noopener"><span>armv7 (<span data-v="size.armv7">{e(size["armv7"])}</span>)</span></a></p>
<dl class="dl-meta"><div><dt>Play version</dt><dd>1.0.0</dd></div><div><dt>Direct APK</dt><dd data-v="versionName">{e(v["versionName"])}</dd></div><div><dt>APK date</dt><dd data-v-date="released">{e(nice_date(v["released"]))}</dd></div><div><dt>Needs</dt><dd>Android 8 or newer</dd></div></dl>
<p class="dl-badges"><a class="badge" href="../about/" style="text-decoration:none"><span><small>Open source</small><b>About &amp; press kit</b></span></a><span class="badge ios"><span><small>iPhone</small><b>On the roadmap</b></span></span></p>
<p class="small">Every release archive and checksum is on <a href="{LATEST}">GitHub Releases</a>.</p>
</div>
</div>
<figure class="dl-qr" aria-labelledby="qr-cap">{qr_svg(URL + "download/")}<figcaption id="qr-cap">On a computer? Scan this with your phone to open this page there.</figcaption></figure>
</div>
</header>
<div class="legal-grid">
<aside class="toc"><div class="inner"><details><summary><span class="t-label">On this page</span><span class="t-now" aria-hidden="true"></span></summary><ol><li><a href="#play">Google Play</a></li><li><a href="#install">Direct APK install</a></li><li><a href="#which">Which APK build</a></li><li><a href="#check">Check the APK</a></li><li><a href="#safe">Is this safe?</a></li><li><a href="#updates">Updates</a></li><li><a href="#iphone">iPhone</a></li><li><a href="#new">APK release notes</a></li></ol></details></div></aside>
<article class="prose">
<h2 id="play">Google Play (recommended)</h2>
<p>Installing from <a href="{PLAY_URL}" rel="noopener">Google Play</a> gives you automatic updates and the latest v1.0.0 release. If you previously installed a sideloaded APK, install Kynetix from Google Play and sign in with the same account; your meals, workouts and settings are synced to your account.</p>

<h2 id="install">Direct APK install (sideload)</h2>
<ol class="steps">
<li><span>Tap <strong>Direct APK (arm64)</strong> above on your phone. Your browser saves the file (it ends in <code>.apk</code>).</span></li>
<li><span>Open the downloaded file from the notification or your Downloads.</span></li>
<li><span>Android asks to allow installing apps from your browser. Tap <strong>Settings</strong>, switch on <strong>Allow from this source</strong>, then go back.</span></li>
<li><span>Tap <strong>Install</strong>. When it finishes, tap <strong>Open</strong> and sign in.</span></li>
</ol>
<p>Done? You can switch <strong>Allow from this source</strong> back off for your browser in Settings.</p>

<h2 id="which">Which APK build do I need?</h2>
<p>Google Play automatically picks the right split for your phone. For direct APK sideloading, almost every phone needs <strong>arm64</strong>; pick <strong>armv7</strong> only for older phones where arm64 says "App not installed".</p>

<h2 id="check">Check the APK (optional)</h2>
<p>Each direct APK has a SHA-256 checksum matching the file published on GitHub Releases.</p>
<div class="sha"><p><b>arm64</b> <code data-v="sha256.arm64">{e(sha["arm64"])}</code> <button type="button" class="copy" data-copy="sha256.arm64">Copy</button></p>
<p><b>armv7</b> <code data-v="sha256.armv7">{e(sha["armv7"])}</code> <button type="button" class="copy" data-copy="sha256.armv7">Copy</button></p></div>
<p>On a computer: <code>certutil -hashfile file.apk SHA256</code> (Windows) or <code>shasum -a 256 file.apk</code> (Mac and Linux). The full list is in <code>SHA256SUMS.txt</code> on the <a href="{LATEST}">release page</a>.</p>

<h2 id="safe">Is this safe?</h2>
<details class="qa" open><summary><h3>Who made this app?</h3><i aria-hidden="true"></i></summary><div class="qa-a"><p>Kynetix, built and signed by Dhruv Gupta. The direct APK and Google Play release share the same upload key pedigree.</p></div></details>
<details class="qa"><summary><h3>Why does Android warn on sideloaded APKs?</h3><i aria-hidden="true"></i></summary><div class="qa-a"><p>Android warns about any APK installed outside Google Play. That's standard Android behavior. If you prefer Play Store verification and automatic updates, install directly from <a href="{PLAY_URL}" rel="noopener">Google Play</a>.</p></div></details>
<details class="qa"><summary><h3>What does the app do with my data?</h3><i aria-hidden="true"></i></summary><div class="qa-a"><p>No ads, no selling data and no third-party trackers. Everything is explained in plain words in the <a href="../privacy/">privacy policy</a>, and you can delete your account and data from inside the app.</p></div></details>
<details class="qa"><summary><h3>Does it cost anything?</h3><i aria-hidden="true"></i></summary><div class="qa-a"><p>No. Kynetix is free, with zero ads.</p></div></details>

<h2 id="updates">Updates</h2>
<p>Google Play updates arrive automatically. Sideloaded APK builds check for newer versions and direct you to Google Play. Your meals, workouts and settings live in your account, so switching to Play never loses data.</p>

<h2 id="iphone">iPhone</h2>
<p>Not yet. Kynetix is Android first, and an iPhone version is on the roadmap with no date yet.</p>

<h2 id="new">APK release notes</h2>
<ul>{notes}</ul>
<p>Questions or a problem installing? Email <a href="mailto:kynetix.app@gmail.com">kynetix.app@gmail.com</a>, or once you're in, Profile &gt; Talk to us.</p>
</article>
</div>
</div>
</main>
'''


def write():
    f = SITE / "download/index.html"
    f.parent.mkdir(parents=True, exist_ok=True)
    if f.exists():
        s = f.read_text(encoding="utf-8")
    else:
        s = (SITE / "terms/index.html").read_text(encoding="utf-8")
    s = re.sub(r'<main id="main">.*?</main>\n', lambda _: main_html(), s, count=1, flags=re.S)
    f.write_text(s, encoding="utf-8", newline="\n")

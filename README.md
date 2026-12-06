<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/kynetix-wordmark-dark-theme.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/brand/kynetix-wordmark-light-theme.svg">
    <img alt="Kynetix" src="docs/brand/kynetix-wordmark-light-theme.svg" width="360">
  </picture>
</p>

<h3 align="center">Real food. Real lifts. One coach.</h3>

<p align="center">
  A calorie and training tracker built for how people in India actually eat.<br>
  Type "2 roti, 1 katori dal" and it gets it. Log your sets, catch your PRs,<br>
  and ask Kyno, the coach, why Tuesday's bench felt so heavy.
</p>

<p align="center">
  <a href="https://play.google.com/store/apps/details?id=com.kynetix.app"><b>Google Play</b></a> &nbsp;·&nbsp;
  <a href="https://dhruvgupta-24.github.io/Kynetix/">Website</a> &nbsp;·&nbsp;
  <a href="https://dhruvgupta-24.github.io/Kynetix/download/">Download</a> &nbsp;·&nbsp;
  <a href="https://dhruvgupta-24.github.io/Kynetix/privacy/">Privacy</a> &nbsp;·&nbsp;
  <a href="https://dhruvgupta-24.github.io/Kynetix/terms/">Terms</a> &nbsp;·&nbsp;
  <a href="https://dhruvgupta-24.github.io/Kynetix/delete-account/">Delete account</a>
</p>

<p align="center">
  <a href="https://play.google.com/store/apps/details?id=com.kynetix.app"><img alt="Get it on Google Play" src="https://img.shields.io/badge/Google%20Play-Live-FF6A3D?logo=googleplay&logoColor=white"></a>
  <img alt="Android" src="https://img.shields.io/badge/platform-Android-3DDC84?logo=android&logoColor=white">
  <img alt="Flutter" src="https://img.shields.io/badge/Flutter-3.41-02569B?logo=flutter&logoColor=white">
  <img alt="Supabase" src="https://img.shields.io/badge/Supabase-Postgres%20%2B%20RLS-3FCF8E?logo=supabase&logoColor=white">
</p>

<p align="center"><sub>Live on <a href="https://play.google.com/store/apps/details?id=com.kynetix.app">Google Play</a> for Android (<a href="https://dhruvgupta-24.github.io/Kynetix/download/">direct APK</a> also available). iPhone later.</sub></p>

<br>

<p align="center">
  <img src="docs/readme/hero.png" width="860" alt="Three Kynetix screens: the home screen with today's calorie ring, a live workout set, and Kyno answering a diet question">
</p>

---

## What it does

**Food**
- Log meals in your own words. "2 roti, 1 katori dal, some aloo sabzi" works. So does hostel mess food.
- Indian portions are first class: katori, roti, bowls, pieces, plates.
- Barcode scanning for packaged food (Open Food Facts), plus your own saved products.
- Calories and protein rings, with daily targets that follow your training days.
- It learns from your edits. Fix a meal once and it remembers.

**Training**
- Splits, sets, reps, rest timers, supersets, warm-ups.
- PRs detected for you, with a small celebration you earned.
- History, progression charts and a muscle map of what you actually trained.

**Kyno, the coach**
- An AI coach that reads your food and your training together, so "why do my lifts feel heavy" gets an answer that knows you ate 900 kcal yesterday.
- Send a photo of a plate or a menu and ask what fits.
- Optional: connect your own ChatGPT account to power Kyno.
- Kyno can be wrong. It is not medical advice, and it says so.

**Share cards**
- Finish a workout, pick a style: Poster, Receipt, Skyline, In real terms, Sticker. Post it. Be insufferable.

**Widgets**
- Home screen widgets in four sizes, so you can check your rings without opening anything. See [Widgets](#widgets) below.

**Health Connect**
- Reads steps, weight, sleep and HRV. Read only. Kynetix never writes to Health Connect.

**Feedback**
- Send feedback from anywhere in the app. It lands in a real inbox, read by a real person.

**Privacy**
- Your rows are yours: user data sits behind Postgres row level security.
- Delete your account from inside the app, or from the [web page](https://dhruvgupta-24.github.io/Kynetix/delete-account/). It actually deletes.

---

## Screens

<table>
  <tr>
    <td align="center"><img src="docs/readme/home.jpg" width="170" alt="Home: calories and protein rings"><br><sub>Today, at a glance</sub></td>
    <td align="center"><img src="docs/readme/meal.jpg" width="170" alt="Logging a meal in plain words"><br><sub>Type it like you'd say it</sub></td>
    <td align="center"><img src="docs/readme/workout.jpg" width="170" alt="Live workout logging"><br><sub>Sets, reps, rest</sub></td>
    <td align="center"><img src="docs/readme/kyno_answer.jpg" width="170" alt="Kyno answering a diet question"><br><sub>Straight answers</sub></td>
  </tr>
</table>

<details>
<summary>More screens</summary>
<br>
<table>
  <tr>
    <td align="center"><img src="docs/readme/train.jpg" width="170" alt="Training tab with splits"><br><sub>Your split, your week</sub></td>
    <td align="center"><img src="docs/readme/done.jpg" width="170" alt="Workout complete summary"><br><sub>Session saved</sub></td>
    <td align="center"><img src="docs/readme/kyno_empty.jpg" width="170" alt="Kyno coach chat, empty state"><br><sub>Ask Kyno anything</sub></td>
  </tr>
</table>
</details>

### Share cards

Five styles, all from the same Push Day. Graphite shown; each also comes on paper or over your own photo.

<table>
  <tr>
    <td align="center"><img src="docs/readme/card-poster.jpg" width="140" alt="Poster share card"><br><sub>Poster</sub></td>
    <td align="center"><img src="docs/readme/card-receipt.jpg" width="140" alt="Receipt share card"><br><sub>Receipt</sub></td>
    <td align="center"><img src="docs/readme/card-skyline.jpg" width="140" alt="Skyline share card"><br><sub>Skyline</sub></td>
    <td align="center"><img src="docs/readme/card-equivalent.jpg" width="140" alt="In real terms share card: 33 auto rickshaws"><br><sub>In real terms</sub></td>
    <td align="center"><img src="docs/readme/card-sticker.jpg" width="140" alt="Transparent sticker share card over a photo"><br><sub>Sticker</sub></td>
  </tr>
</table>

Full-size renders live in [`docs/share-cards/`](docs/share-cards/).

### Widgets

Your rings on the home screen. No app needed. Four sizes, captured on a real phone.

<table>
  <tr>
    <td align="center" valign="bottom"><img src="docs/readme/widget-2x2-rings.jpg" width="200" alt="2x2 widget: rings with 1,901 kcal left and 117 g protein"><br><sub>2x2 &nbsp;Rings</sub></td>
    <td align="center" valign="bottom"><img src="docs/readme/widget-4x2-wide.jpg" width="408" alt="4x2 widget: rings plus carbs, fat and fiber bars for Legs day"><br><sub>4x2 &nbsp;Rings and macros</sub></td>
  </tr>
  <tr>
    <td align="center" valign="bottom"><img src="docs/readme/widget-2x4-tall.jpg" width="200" alt="2x4 widget: rings, five macro bars and a Log meal button"><br><sub>2x4 &nbsp;Every macro, plus Log meal</sub></td>
    <td align="center" valign="bottom"><img src="docs/readme/widget-4x4-day.jpg" width="408" alt="4x4 widget: rings, calorie and protein bars, carbs, fat and fiber rings, and a Log meal button"><br><sub>4x4 &nbsp;The whole day</sub></td>
  </tr>
</table>

---

## How it's built

| Layer | What |
| --- | --- |
| App | Flutter (Dart), Android first. Plain `setState`, local cache in SharedPreferences, sessions in secure storage. |
| Data | Supabase Postgres with row level security on user data. Supabase Auth. |
| Server | Supabase Edge Functions (Deno, TypeScript). |
| AI | Gemini, then Groq, then OpenRouter free models as fallback. Or the user's own ChatGPT, if they link it. |
| Food data | Built-in Indian food knowledge plus Open Food Facts for barcodes. |

```
  Flutter app (kynetix_ui)
     |            |                          |
     |            v                          v
     |      Supabase Auth            Supabase Postgres (RLS)
     |                                        ^
     v                                        |
  Supabase Edge Functions  -------------------+
     |-- ai-chat-router     auth, per-user rate limits, provider fallback
     |-- ai-meal-coach      builds Kyno's context from your logs
     |-- delete-account     wipes your data and your login
     |-- openai-link-*      optional "connect your ChatGPT" flow
     v
  Gemini -> Groq -> OpenRouter (free models)
```

AI keys live only on the server. The app ships with no provider keys. Every AI call goes through `ai-chat-router`, which checks who you are, caps request size, and enforces per-minute and per-day limits per user.

---

## Run it locally

You need Flutter (stable, 3.41.x is what it's built on), the Android SDK, and a device or emulator. Your own Supabase project if you want the backend.

```bash
cd kynetix_ui
flutter pub get
```

Two config files are gitignored. Copy the templates and fill them in:

```bash
cp lib/config/supabase_secrets.example.dart lib/config/supabase_secrets.dart
cp lib/config/secrets.example.dart lib/config/secrets.dart
```

- `supabase_secrets.dart` needs your Supabase project URL and its anon (publishable) key. Nothing else.
- `secrets.dart` stays empty. The app holds no AI keys on purpose.

Then:

```bash
flutter run
```

**Backend (optional).** Schema lives in `supabase/migrations`, functions in `supabase/functions`. AI provider keys are Supabase secrets, never app config:

```bash
npx supabase db push
npx supabase secrets set GEMINI_API_KEY=... GROQ_API_KEY=... OPENROUTER_API_KEY=...
npx supabase functions deploy ai-chat-router
```

**Tests.**

```bash
cd kynetix_ui
flutter test
```

Edge function tests (shared helpers) run with `deno test` inside `supabase/functions`.

---

## Project layout

```
kynetix_ui/            Flutter app
  lib/screens/         Home, meals, training, Kyno, profile, onboarding
  lib/services/        Nutrition pipeline, workout engine, Kyno, Health Connect, sync
  lib/widgets/         Share cards, charts, muscle map, sheets
  lib/config/          Theme and the (gitignored) secrets files
  android/             Native bits, including home screen widgets
  test/                Unit and widget tests
supabase/
  functions/           Edge functions (ai-chat-router, ai-meal-coach, delete-account, ...)
  migrations/          Postgres schema and RLS
  templates/           Auth email templates
site/                  The website (GitHub Pages): landing, download, learn hub, privacy, terms, delete account
docs/                  Design notes, screenshots, brand assets
```

---

## Privacy and data

Short version: we keep what's needed to run the app, nothing gets sold, and deletion is real.

- [Privacy policy](https://dhruvgupta-24.github.io/Kynetix/privacy/)
- [Terms](https://dhruvgupta-24.github.io/Kynetix/terms/)
- [Delete your account](https://dhruvgupta-24.github.io/Kynetix/delete-account/)

---

## Roadmap

- [x] Google Play launch ([`com.kynetix.app`](https://play.google.com/store/apps/details?id=com.kynetix.app), Dec 2026).
- [ ] iPhone. Later. It's on the list, not on the calendar.

---

## Docs

- [Play launch guide](docs/PLAY_LAUNCH_GUIDE.md): the checklist for getting Kynetix onto Google Play.

---

## Contact

Found a bug? Got an idea? Use feedback in the app, or write to **kynetix.app@gmail.com**.

Built and run by Dhruv Gupta.

---

## License and credits

Licensed under the MIT License. See [LICENSE](LICENSE) for details.

- Fonts: [Inter](https://rsms.me/inter/), Inter Tight and [Bricolage Grotesque](https://github.com/ateliertriay/bricolage), under the SIL Open Font License. License files ship in `kynetix_ui/assets/fonts/`.
- Barcode product data: [Open Food Facts](https://world.openfoodfacts.org/), available under the Open Database License (ODbL).
- More third party notes in [`kynetix_ui/NOTICE.md`](kynetix_ui/NOTICE.md).

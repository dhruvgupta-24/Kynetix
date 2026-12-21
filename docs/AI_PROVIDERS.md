# AI providers and external services

Audit of 2026-12-21. Every fact was read from the provider's own pricing,
model or terms page that day; re-check before relying on it later (free tiers
and model line-ups change month to month).

## What runs (supabase/functions/shared/free_providers.ts)

Adults: the person's own ChatGPT (if linked), then

| Provider | Conversations (coach, weekly summary) | Quick jobs (meal estimate, label read) | Photos |
|---|---|---|---|
| Gemini | gemini-helium → gemini-3.6-flash → gemini-3.5-flash-lite | gemini-3.5-flash-lite → gemini-helium | helium / flash-lite |
| Groq (free) | gpt-oss-120b → gpt-oss-20b → qwen3.8-27b | gpt-oss-20b first | qwen3.8-27b (Preview) |
| OpenRouter (free) | z-ai/glm-5.3:free only (zero data retention, data collection denied) | same | none |

Teens (13 to 17): Groq, then OpenAI gpt-6-luna. Never Gemini or OpenRouter
(their terms require users to be 18).

Each model list can be overridden with a comma-separated Supabase secret:
GEMINI_TEXT_MODELS, GEMINI_VISION_MODELS, GEMINI_FAST_TEXT_MODELS,
GEMINI_FAST_VISION_MODELS, GROQ_TEXT_MODELS, GROQ_FAST_TEXT_MODELS,
GROQ_VISION_MODELS, GROQ_TEEN_TEXT_MODELS, OPENROUTER_TEXT_MODELS,
OPENROUTER_VISION_MODELS, OPENAI_TEEN_MODELS, OPENAI_TEEN_VISION_MODELS.

## Owner actions (accounts and money; code cannot do these)

1. **Gemini: link billing to the Gemini API project** (Google AI Studio >
   project > Billing; Tier 1 needs a $5 prepay). Without it the free tier's
   terms let Google's reviewers read requests and forbid personal data, which
   health logs are. At today's volume (5 to 20 requests a day) the cost is
   about $2 a month (estimate). Set a budget alert. If you would rather not
   pay, remove the GEMINI_API_KEY secret: Groq then answers first (no
   training, 100 requests a day per model on the free plan).
2. **Groq: turn on Zero Data Retention** (console.groq.com > Settings > Data
   Controls). Free for every account.
3. **OpenAI: replace the OPENAI_API_KEY secret.** The stored key returns 401,
   so the teen backup and the teen moderation check are off. gpt-6-luna costs
   $0.10 / $0.50 per million input / output tokens; the moderation endpoint
   is free.
4. **Supabase plan.** The project is on Free: no backups, paused after 7 days
   of low activity, 1-day logs. Pro ($25/month) adds daily backups and never
   pauses. Upgrade before any marketing push; until then keep using the app
   daily and keep your own dumps (DISASTER_RECOVERY.md).
5. **Supabase legacy keys.** The app and functions now use the new
   publishable / secret keys (with the legacy keys as fallback). Once version
   1.2.0 or later is on almost every phone, disable the legacy anon and
   service_role keys in Settings > API Keys (Supabase removes them in early
   2027 anyway).

## Other services

| Service | Status | Notes |
|---|---|---|
| Open Food Facts | Keep | Credit added in-app (ODbL). Add "Packaged food data: (c) Open Food Facts contributors, ODbL" to the Play listing. API v2 still works; v3.6 changes the nutrition structure (plan the move). Contribute label photos back to raise Indian coverage (about half of Indian products have full nutrition). |
| Exercise media (hasaneyldrm/exercises-dataset via jsDelivr) | **Licence risk** | The repo's licence covers code and data, not the GIFs and images (copyright Gym visual; same files as ExerciseDB, whose free tier is non-commercial only). Options: ask AscendAPI (support@ascendapi.com) to confirm Kynetix counts as non-commercial; buy the ExerciseDB V1 dataset ($300) and self-host; or switch to wger media (CC-BY-SA, about 21% coverage). Now pinned to one commit for stability. |
| Indian food values (IFCT 2017) | **Licence risk** | NIN's copyright page forbids storing IFCT values in a product without written permission. Ask NIN (nin@ap.nic.in, ifct2017@gmail.com), or move to CC0 USDA FNDDS / UK CoFID (Open Government Licence) values. |
| Auth emails (Gmail SMTP) | Keep for now | 500 a day cap. A domain (~₹900 a year) unlocks Brevo / ZeptoMail and proper SPF/DKIM/DMARC. |
| Crash reports (in-house) | Add Sentry | Native crashes and ANRs are invisible today. Sentry's free plan: 5,000 errors a month. Needs a DSN from you and a Data safety form update. |
| Analytics (in-house) | Keep | Right call for teens under India's DPDP Act. Nightly 180-day retention now scheduled. |
| Google Sign-In | Migrate | google_sign_in 6 uses the legacy Android API that play-services-auth 22 removed. The build still resolves auth 21 / base 18.5, so it works today; move to google_sign_in 7 (Credential Manager) before any dependency pulls newer Play services. |
| Supabase region | Consider | The project is in Seoul (ap-northeast-2); users are in India. Mumbai (ap-south-1) would cut latency, but means a new project and a data move. |

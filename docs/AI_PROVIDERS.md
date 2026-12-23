# AI providers and external services

Audit of 2026-12-21, with the owner's rule: **nothing paid**. Every fact was
read from the provider's own pricing, model or terms page that day; re-check
before relying on it later (free tiers and model line-ups change monthly).

## What runs (supabase/functions/shared/free_providers.ts)

Adults: the person's own ChatGPT (if linked), then:

| Job | Chain |
|---|---|
| Quick jobs: meal estimate, label read, meal photo (one meal or label, no history) | Gemini free (3.5 Flash-Lite, then Helium) → Groq → OpenRouter (text only) |
| Conversations: Kyno coach, weekly summary (the person's logs) | Groq (gpt-oss-120b → gpt-oss-20b → qwen3.8-27b) → OpenRouter z-ai/glm-5.3:free |

Why: Gemini's unpaid tier lets Google's reviewers read requests and its terms
say not to send personal information, so it only gets the anonymous quick
jobs. Groq does not train on API data. OpenRouter uses only a free model
served with zero data retention, with data collection denied, and takes no
photos. If billing is ever linked to the Gemini project, set the secret
GEMINI_PAID=true and Gemini (Helium first) also answers conversations.

A photo sent in Kyno's chat is a meal photo first: the app has it read by the
quick chain (the photo alone, never the text typed with it), prices the foods
itself, and Kyno then answers in words about the priced meal. Only a photo that
shows no food goes to the conversation chain, where Groq has one vision model
with a small per-minute limit.

Teens (13 to 17): Groq only (free). Never Gemini or OpenRouter (18+ in their
terms). A paid OpenAI backup can be added with OPENAI_TEEN_MODELS=gpt-6-luna.

Each model list can be overridden with a comma-separated Supabase secret:
GEMINI_TEXT_MODELS, GEMINI_VISION_MODELS, GEMINI_FAST_TEXT_MODELS,
GEMINI_FAST_VISION_MODELS, GROQ_TEXT_MODELS, GROQ_FAST_TEXT_MODELS,
GROQ_VISION_MODELS, GROQ_TEEN_TEXT_MODELS, OPENROUTER_TEXT_MODELS,
OPENROUTER_VISION_MODELS, OPENAI_TEEN_MODELS, OPENAI_TEEN_VISION_MODELS.

## Free owner actions

1. **Groq: turn on Zero Data Retention** (console.groq.com > Settings > Data
   Controls). Free.
2. **OpenAI: replace the OPENAI_API_KEY secret** with a new key (creating a
   key is free; the moderation check that screens teen messages is free). The
   stored key returns 401, so the teen moderation check is off; the built-in
   keyword check still runs. Skip this if the account refuses keys without a
   card.
3. **Exercise media: email support@ascendapi.com** to confirm a free app with
   no ads counts as "non-commercial" under the ExerciseDB free terms (the
   images and videos come from that set; © Gym visual). The in-app credit now
   names both.
4. **Indian food values: email NIN** (nin@ap.nic.in, ifct2017@gmail.com) for
   written permission to use IFCT 2017 values in the app. If they say no or
   don't answer, the values can be rebuilt from free, openly licensed data
   (USDA FNDDS, CC0; UK CoFID, Open Government Licence).
5. **Supabase legacy keys:** the app (from 1.2.0) and the functions use the
   new publishable / secret keys, with the legacy ones as fallback. Once 1.2.0
   or later is on almost every phone, disable the legacy anon and
   service_role keys in Supabase > Settings > API Keys (Supabase removes them
   in early 2027 anyway).

## Free-plan safeguards already in place

- **Backups:** the Windows scheduled task "Kynetix DB backup" dumps every
  table nightly at 21:02 into Documents/Kynetix-private/backups (when this PC
  is on). Its daily database read also keeps the free project from pausing.
- **Retention:** pg_cron purges usage events and error reports older than 180
  days (migration 20261221120000).

## Other services

| Service | Status |
|---|---|
| Open Food Facts | Credited in-app and in the listing (ODbL). API v2 still works; v3.6 changes the nutrition structure, so plan the move. |
| Google Sign-In | Moved to google_sign_in 7 (Android Credential Manager), the supported path now that Google removed the old API from Play services. |
| Auth emails | Gmail SMTP (free, about 500 a day). Fine at this size. |
| Crash reports | In-house (Dart errors only). Sentry has a free plan if native crash reports are ever wanted. |
| Analytics | In-house; right call for teens under India's DPDP Act. |
| Supabase region | Seoul; Mumbai would be faster for Indian users but needs a new project and a data move. |

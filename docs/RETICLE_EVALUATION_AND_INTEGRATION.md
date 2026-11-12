# Reticle (`reticlehq/reticle`) Architectural Evaluation & Kynetix Integration Guide

**Document Version:** 1.0.0  
**Target Systems:** Kynetix Web (`site/`), Kynetix Flutter Mobile (`kynetix_ui`), AI Coding Agent Harness  
**Upstream Project:** [github.com/reticlehq/reticle](https://github.com/reticlehq/reticle) | [reticle.sh](https://reticle.sh)  
**License:** Apache-2.0  

---

## 1. Executive Summary

AI coding agents (Claude Code, Cursor, Windsurf, Copilot, Codex, Gemini CLI) can write code rapidly, but they suffer from a severe **Verification Blind Spot**:
* **Diff Reading:** An agent reviewing its own git diff has zero proof that the code actually compiles or runs.
* **Mock Unit Tests:** Traditional unit tests execute in isolated synthetic environments; they never boot the real application runtime, database, or network pipeline.
* **Outside-In Computer Vision:** Vision models guessing at screenshots cannot see silent 500 API responses, failed asynchronous network calls, unhandled promise rejections, or corrupted state.

**Reticle** (`reticlehq/reticle`) solves this by providing a machine-native **runtime perception and proof layer**. Instead of observing applications from the outside via pixels, Reticle embeds a lightweight, dev-only SDK directly *inside* the running program and exposes internal application telemetry to coding agents via the Model Context Protocol (MCP).

---

## 2. Technical Architecture & How Reticle Works

```
┌────────────────────────────────────────────────────────────────────────┐
│                        Local Development Machine                       │
│                                                                        │
│   ┌────────────────────────┐             ┌─────────────────────────┐   │
│   │    AI Coding Agent     │             │    Running Application  │   │
│   │ (Claude / Cursor /     │             │  (Browser / Dev Server) │   │
│   │  Windsurf / Codex)     │             │                         │   │
│   └──────────┬─────────────┘             └────────────┬────────────┘   │
│              │                                        │                │
│              │ MCP Tools                              │ In-App SDK     │
│              │ (reticle_*)                            │ Telemetry      │
│              ▼                                        ▼                │
│   ┌───────────────────────────────────────────────────────────────┐   │
│   │              Reticle Local Server & WebSocket Bridge          │   │
│   │                  (Runs on localhost: no cloud)                │   │
│   └───────────────────────────────────────────────────────────────┘   │
│                                                                        │
│   Captured Signals:                                                   │
│   • Real DOM Tree & Source Mapping (DOM element -> file:line)         │
│   • Network XHR / Fetch Traffic & HTTP Status Codes                   │
│   • Framework Reactive State & Routing Changes                        │
│   • Console Logs, Exceptions, and Swallowed Errors                    │
│   • Concrete Machine Verdict: Pass / Fail / Couldn't Tell             │
└────────────────────────────────────────────────────────────────────────┘
```

### Core Components:
1. **In-App Dev SDK (`@reticlehq/core`, `@reticlehq/react`):** Injected strictly in development mode. Hooks into the DOM, framework lifecycles, and window event listeners.
2. **Source Code Mapping (Babel / Vite Plugins):** Tags live DOM nodes with their source file and line numbers (`file:line`), bypassing limitations in React 19 where `_debugSource` was removed.
3. **Local MCP Server:** Translates agent tool calls into WebSocket instructions that drive and inspect the live application preview.
4. **Local Workspace (`.reticle/`):** Stores flow definitions, baselines, and test run artifacts in the local repository.
5. **Zero Cloud Telemetry:** Operates 100% on localhost; no proprietary code, user data, or network payloads leave the developer's computer.

---

## 3. Applicability to the Kynetix Stack

Kynetix comprises two primary surfaces:
1. **Kynetix Web (`site/`):** Marketing landing page, APK download portal, Google Play closed beta signup, web calorie/macro calculators, and documentation.
2. **Kynetix Mobile Client (`kynetix_ui`):** Offline-first Flutter application (Android & iOS) with local SQLite/SharedPreferences and Supabase backend.

### 3.1 Kynetix Web (`site/`): Immediate Out-of-the-Box Fit
Reticle provides full, native support for modern web environments (React, Next.js, Astro, Svelte, Vue, HTML/JS):

* **Use Case 1: Closed Beta Registration Form Verification**
  * When an AI agent modifies the beta registration flow or input validation on `site/beta/`, Reticle drives the form, submits edge-case email inputs, inspects the network request to Supabase, and confirms whether a 200 OK or 400 Bad Request was returned.
* **Use Case 2: Responsive Layout & Mobile Viewport Audit**
  * Reticle inspects computed DOM styles and checks for overflow errors, misaligned hero assets, or broken download CTA links across screen widths (320px to 1440px).
* **Use Case 3: Console & Asset Integrity Checks**
  * Verifies that all video embeds (`https://youtu.be/8u-Pp6TAlD4`), APK download links, and SVG brand icons load without 404s or Mixed Content warnings.

### 3.2 Kynetix Mobile (`kynetix_ui` - Flutter): Architectural Assessment
* **Current Compatibility:** Reticle's published SDKs currently target JavaScript and TypeScript runtimes (browsers, Electron, Tauri). There is no official native Dart or Flutter SDK for Android/iOS APKs running on emulators.
* **Existing Kynetix Mobile Verification Stack:**
  * Unit, regression, and algorithmic stress testing: Native `flutter test` (e.g. `dynamic_portion_estimation_test.dart`, `portion_anchor_source_of_truth_test.dart`).
  * Android Emulator UI Automation: ADB and `mobile-mcp` (`npx -y @mobilenext/mobile-mcp@latest`) to drive the booted device, inspect UI hierarchies, and capture screenshots.
* **Flutter Web Support:**
  * When running `kynetix_ui` as a Flutter Web build (`flutter run -d chrome`), Reticle can monitor the host HTML canvas/DOM container, console outputs, and outgoing HTTP requests.
* **The "Inside-Out" Blueprint for Kynetix Flutter:**
  * The core architectural philosophy of Reticle (inside-out telemetry over outside-in vision guessing) can be mirrored in Kynetix Flutter via a lightweight debug service:
    1. Hook into `FlutterError.onError` and `PlatformDispatcher.instance.onError`.
    2. Expose internal nutrition pipeline resolution traces and SQLite transaction states via a local HTTP/WebSocket port in debug builds.
    3. Expose these endpoints to AI coding agents via a custom MCP tool (`kynetix_runtime_inspect`), giving the agent inside-out perception of the running Flutter app.

---

## 4. Integration Matrix & Implementation Status

| System Surface | Technology | Reticle Compatibility | Implementation Status |
|---|---|---|---|
| **Marketing Web App (`marketing/store-screenshots`)** | Next.js 16 / React 19 | **Full (Native)** | **APPLIED & WIRED**: `@reticlehq/react` and `@reticlehq/next` installed. `withReticle` wired in `next.config.mjs`, `ReticleDev` mounted in `src/app/layout.tsx`. Typecheck and production build pass with 0 errors. |
| **Kynetix Landing Page (`site/`)** | Web / Static HTML / JS | **Full (Native)** | Compatible via local preview server script injection or Astro/Vite plugins. |
| **Flutter Mobile (`kynetix_ui`)** | Flutter / Dart | **Architectural Blueprint** | Reticle's published SDKs target JavaScript runtimes. Flutter verification uses `flutter test` and `mobile-mcp` (ADB emulator control), following the inside-out perception architecture. |
| **Agent Core Playbooks** | `00-AGENT-CORE.md` | **Integrated** | Documented under Section 1.2, Section 3 (MCP Directory) and Section 4 (Agent Workflow Skills). |
| **Engineering Standards** | `02-ENGINEERING.md` | **Integrated** | Documented under Section 1.3 as the machine-native inside-out verification standard. |

---

## 5. Live Verification & Agent Configuration

Reticle is installed on this machine and registered across all AI agent tools:

1. **Global Server & MCP Bridge:**
   - Package: `@reticlehq/server` installed globally.
   - MCP Server registered with Antigravity, Claude Code, Cursor, Gemini CLI, and Codex.
2. **Next.js Web Application Integration (`marketing/store-screenshots`):**
   - Config: `.reticle.json`, `RETICLE.md`, `CLAUDE.md`, `AGENTS.md` generated.
   - In-app dev sensor: `src/app/reticle-dev.tsx` mounted conditionally in `src/app/layout.tsx` (`NODE_ENV === 'development'`).
   - Turbopack compiler bridge: `withReticle(nextConfig)` in `next.config.mjs`.
   - Verification: `npm run typecheck` and `npm run build` pass with 0 errors.


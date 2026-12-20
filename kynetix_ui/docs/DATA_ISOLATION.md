# Data Isolation Architecture Contract

## Purpose

This document defines the **user isolation guarantees** for Kynetix's nutrition memory layer.
It is a binding architecture contract: any future change that weakens these guarantees is a
**security regression** and must be explicitly reviewed.

---

## Threat Model

| Threat | Description |
|--------|-------------|
| **Cross-user data bleed** | User A's personal food overrides or recurring meals are served to User B after an account switch on the same device. |
| **Race-condition bleed** | A cache read wins a race against `clearAll()`, returning stale user-A data while user-B's session is hydrating. |
| **Partial-clear bleed** | One cache layer is cleared but another is not, leaving stale data in memory even though SharedPreferences is clean. |

---

## Fail-Closed Design

All three nutrition memory stores implement **fail-closed semantics**:

> If the guard is not in the `Ready` state for the **currently authenticated user**, every
> lookup returns `null`. The system prefers returning no data over returning wrong data.

This applies to:
- `UserNutritionMemory.lookup()` — per-ingredient atomic corrections
- `MealMemory.lookup()` / `lookupRecurring()` — AI-confirmed recurring meals
- `MealMemory.lookupExactKnownFood()` — user-learned known foods (bootstrap defaults always safe)
- `PersonalNutritionMemory.lookupExact()` — user-added overrides only (built-ins always safe)
- `PersonalNutritionMemory.lookupTemplate()` — user-added overrides only (built-ins always safe)

### Defense-in-Depth Cache Ownership Verification

To guard against edge cases where the authentication context changes without triggering a full reset, each individual cache layer implements cache-level ownership verification:
1. When any write is performed (e.g. `saveOverride`, `store`, `storeKnownFood`), the cache saves the active user ID (`_ownerUserId = NutritionHydrationGuard.instance.currentUserId`).
2. During initialization (`init()`), each cache loads its cached owner ID from SharedPreferences (`cached_owner_user_id_v1`).
3. On every read lookup of user-specific data, the cache verifies that `_ownerUserId == currentUserId` (retrieved via `NutritionHydrationGuard.instance.currentUserId`, which delegates to Supabase auth in production and supports test overrides).
4. If there is a mismatch, the lookup **fails closed** and returns `null`. Any mismatch in `_LoggedInGateState` (or on app cold launch) immediately triggers a call to `PersistenceService.reset()` to purge the stale user's profile and cache.

---

## Gate: NutritionHydrationGuard

`NutritionHydrationGuard` is a singleton with three states:

```
NotReady  ──beginHydration()──▶  Hydrating  ──markComplete(userId)──▶  Ready
   ▲                                                                        │
   └─────────────────────── reset() ◀──────────────────────────────────────┘
```

| State | `isReadyForCurrentUser` | Meaning |
|-------|------------------------|---------|
| `NotReady` | `false` | Pre-login or post-logout. All caches blocked. |
| `Hydrating` | `false` | Cloud sync in progress. Caches blocked until complete. |
| `Ready(userId)` | `true` only when `userId == currentAuthUserId` | Data safe to serve. |

The guard stores the **userId it was hydrated for**. Even in `Ready` state, if the
authenticated user changes (e.g. deep-link or OS-level account switch) without going through
the proper logout sequence, all caches will return `null`.

---

## Account Switch Sequence (Enforced)

The following sequence is enforced in `AuthService.signOut()` and `PersistenceService.reset()`.
The order is **not negotiable** — deviating from it reopens the race condition.

```
1. NutritionHydrationGuard.instance.reset()   ← FIRST: closes the gate
2. PersonalNutritionMemory.instance.clearAll()
3. MealMemory.instance.clearAll()
4. UserNutritionMemory.instance.clearAll()
5. QuickAddService.instance.resetAll()
6. EatingPatternService.instance.resetAll()
7. WorkoutService.instance.clearAll()
8. SharedPreferences explicit key removal (belt-and-suspenders)
9. supabase.auth.signOut()                    ← LAST: revokes JWT
```

After step 1, **any nutrition memory read returns `null`**, regardless of what data is still
in in-memory maps. Steps 2–4 then wipe the in-memory maps. Step 8 ensures the SharedPreferences
backing store is also clean.

---

## Login / Re-hydration Sequence

```
supabase.auth.signIn / signInWithIdToken
  │
  ▼
AuthGate detects new session
  │
  ├── Quick-pass path (onboarding done + local profile cached):
  │     NutritionHydrationGuard.instance.markComplete(session.user.id)
  │     → Show AppShell immediately
  │     → CloudSyncService.hydrateFromCloud() runs in background
  │         (markComplete already called, so guard is Ready during sync)
  │
  └── Full sync path:
        CloudSyncService.hydrateFromCloud()
          ├── beginHydration()         ← gate enters Hydrating
          ├── ... fetch from Supabase ...
          └── markComplete(userId)     ← gate enters Ready(userId)
```

After `markComplete(userId)`, all cache lookups are unblocked for that specific user.

---

## Per-Service Isolation Details

### `UserNutritionMemory`
- **Scope:** Per-ingredient atomic calorie/protein corrections made by the user.
- **Guard check:** `lookup()` returns `null` if guard is not ready.
- **`clearAll()`:** Clears `_overrides`, sets `_ready = false`, removes `user_meal_overrides_v1` pref.
- **Re-init:** `init()` is called again on next login via `PersistenceService.load()`.

### `MealMemory`
- **Scope:** AI-confirmed recurring meals, candidate promotions, user-learned known foods.
- **Guard check:** `lookup()`, `lookupRecurring()`, and `lookupExactKnownFood()` all check the guard.
  - Exception: bootstrap-compiled `_knownFoods` entries (identical for all users) are always served.
- **`clearAll()`:** Clears `_store`, `_candidates`, `_knownFoods`, sets `_initialized = false`,
  removes all three pref keys, then immediately restores bootstrap defaults.

### `PersonalNutritionMemory`
- **Scope:** User-added personal food overrides and templates. Nothing is compiled in: the
  old `_defaultTemplates` (one person's meals served to every account) were removed on
  2026-12-20.
- **Guard check:** `lookupExact()` and `lookupTemplate()` FAIL CLOSED (guard ready and owner
  matches), like every other per-user store.
- **`clearAll()`:** Clears `_userOverrides`, sets `_initialized = false`, removes `personal_nutrition_memory_v1` pref.

---

## What Is NOT Isolated

The following are **intentionally shared** across users and are safe to serve before hydration:

| Data | Reason |
|------|--------|
| Bootstrap `_defaultKnownFoods` in `MealMemory` | Generic compiled-in foods (whey, tofu, peanut butter, toned milk), identical for all users. They price foods but are never suggested as "your" foods. |
| The global food list (`shared_foods`, read by `SharedFoodService` through `shared_food_numbers`) | Macros only: each single food's numbers per unit, set by the first ADULT account to log it and never changed afterwards (an edit stays in the editor's own memory). No identities are ever returned; served only for names the caller asks for. Whole meals, history and suggestions are never shared. Device cache cleared at sign-out. |
| `UserProfile` / `currentUserProfile` | Wiped by `PersistenceService.reset()` at logout. |
| Day logs | Wiped by `PersistenceService.reset()` at logout. |

---

## Testing

The isolation guarantees are verified by `test/user_isolation_test.dart`, which covers:

1. Guard starts in `NotReady` state.
2. All caches return `null` when guard is `NotReady`.
3. Guard transitions correctly: `NotReady → Hydrating → Ready`.
4. Caches return data after `markComplete()`.
5. `reset()` returns guard to `NotReady`.
6. Caches return `null` again after `reset()`.
7. `markComplete()` with wrong userId leaves guard in `NotReady`.
8. Full account-switch sequence produces clean isolation.
9. `clearAll()` on each service wipes in-memory + SharedPreferences data.
10. Bootstrap defaults are served even when guard is `NotReady` (known foods only).
11. User overrides in `PersonalNutritionMemory` are blocked when guard not ready.
12. `PersonalNutritionMemory` has no compiled-in templates for anyone
    (`test/remembered_suggestions_isolation_test.dart`).
13. `MealMemory.lookupExactKnownFood()` serves bootstrap defaults before guard is ready.
14. `UserNutritionMemory.lookup()` returns `null` when guard is `NotReady`.

## Macros are shared, suggestions and edits are not

- **Suggestions** ("Remembered" under the composer, `SavedMealService`) are built from the
  signed-in account's own logs, saved foods and scanned packs only, and fail closed before
  hydration. Another account's meal never appears, even when the text matches. Only what is
  still in the log is offered: a meal deleted from every day (here or on another device),
  and a saved food no logged meal has any more, are not suggested. The memories are kept,
  so Undo, or logging it again, brings the suggestion back.
- **The phone's meal memory prices the same way** (`MealMemory.loggedKeys`, wired by
  `UserSessionCoordinator` to `SavedMealService.loggedMemoryKeys`): numbers from a meal
  that is no longer in the log stop pricing that food. Removing a food from "Your foods"
  (`UserNutritionMemory.deleteOverride`) also forgets the phone's copy of its numbers
  (`MealMemory.forgetFoods`), so the list or Kyno prices it again.
- **The global food list** (`public.shared_foods`): one row per single food and unit, filled
  by a trigger on `day_logs` (migration v4, `20261220200000_shared_foods_rules_v4.sql`).
  The first proven adult (confirmed 18+, an age of 18 or more, or an 18+ birthday) to log a
  food defines it. Only items the app marks `"share": true` are offered: the meal editor sets
  it when the person logs a food with sharing on, unless the numbers are an untouched
  offline guess or were resized to the person's eating style (both stay personal). Older app
  versions never write the mark, so their logs never add. On an edited day only the items
  new to that day are offered. Never added: teen or unknown-age accounts, accounts with
  `profiles.share_foods = false` (Settings > Privacy & legal, or by email), whole meals,
  names with a meal word or starting with an amount, numbers that disagree with their
  macros (4/4/9 kcal per g more than 1.3x or, with carbs and fat known, under 0.6x the
  calories) or exceed 9.5 kcal per g, and more than 300 new foods per account per day
  (serialised per account). `created_by` is never returned to other users; curators
  (`app_curators`) can search, correct and remove entries (`curator_*_shared_food` RPCs,
  Settings > Shared food list).
- **Macros** for a food nobody on the phone knows come, after the person's own memory and
  the curated tables and before AI, from `SharedFoodService` (`shared_food_numbers`).
- **Edits stay personal.** A food on the list never changes. Someone who edits it keeps the
  edit in their own `user_nutrition_memory`, which beats the list for them only.
- The owner's foods (their saved foods, then foods only in their logged days, latest first)
  were put on the list once on 2026-12-20 at their request. Other accounts' past logs were
  not added retroactively; their foods join as they log them.
- Verified by `test/shared_food_numbers_test.dart`, `test/edits_stay_personal_widget_test.dart`,
  `test/remembered_suggestions_isolation_test.dart`, `test/food_sharing_preference_test.dart`
  and rolled-back dry runs on the live database of v3 (trigger, first-wins, edits, teens,
  filters, daily cap, grants, malformed days never failing) and v4 (17 checks: the share
  mark, offline guesses, eating-style scaling, meal words, macro consistency, units with
  odd spaces, opt-out, adult proof, new-items-only trigger, curator access).

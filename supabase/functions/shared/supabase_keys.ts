// Supabase API keys for Edge Functions.
//
// Supabase is retiring the legacy anon / service_role JWT keys (early 2027).
// The runtime injects the new keys as JSON maps keyed by name:
//   SUPABASE_PUBLISHABLE_KEYS = {"default":"sb_publishable_..."}
//   SUPABASE_SECRET_KEYS      = {"default":"sb_secret_..."}
// These helpers prefer the new keys and fall back to the legacy variables, so
// functions keep working before, during and after the switch-off.

export type EnvGet = (name: string) => string | undefined;

const denoEnv: EnvGet = (name) => Deno.env.get(name);

function fromMap(raw: string | undefined, name: string): string {
  if (!raw || !raw.trim()) return '';
  try {
    const map = JSON.parse(raw) as Record<string, unknown>;
    const pick = map[name] ?? Object.values(map)[0];
    return typeof pick === 'string' ? pick.trim() : '';
  } catch {
    return '';
  }
}

/** Low-privilege key (row-level security applies): new publishable key, else
 *  the legacy anon key. */
export function publishableKey(env: EnvGet = denoEnv, name = 'default'): string {
  return fromMap(env('SUPABASE_PUBLISHABLE_KEYS'), name) || (env('SUPABASE_ANON_KEY') ?? '').trim();
}

/** Admin key (bypasses row-level security): new secret key, else the legacy
 *  service_role key. Server-side only. */
export function secretKey(env: EnvGet = denoEnv, name = 'default'): string {
  return fromMap(env('SUPABASE_SECRET_KEYS'), name) || (env('SUPABASE_SERVICE_ROLE_KEY') ?? '').trim();
}

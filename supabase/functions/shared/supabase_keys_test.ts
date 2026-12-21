// deno test --allow-env supabase/functions/shared/supabase_keys_test.ts
import { publishableKey, secretKey } from './supabase_keys.ts';

function eq(a: unknown, b: unknown, msg: string) {
  if (a !== b) throw new Error(`${msg}: ${JSON.stringify(a)} !== ${JSON.stringify(b)}`);
}
const envOf = (vars: Record<string, string>) => (k: string) => vars[k];

Deno.test('new keys win over the legacy ones', () => {
  const env = envOf({
    SUPABASE_PUBLISHABLE_KEYS: '{"default":"sb_publishable_new"}',
    SUPABASE_SECRET_KEYS: '{"default":"sb_secret_new"}',
    SUPABASE_ANON_KEY: 'legacy.anon.jwt',
    SUPABASE_SERVICE_ROLE_KEY: 'legacy.service.jwt',
  });
  eq(publishableKey(env), 'sb_publishable_new', 'publishable');
  eq(secretKey(env), 'sb_secret_new', 'secret');
});

Deno.test('legacy keys still work when the new ones are absent or unreadable', () => {
  eq(publishableKey(envOf({ SUPABASE_ANON_KEY: 'legacy.anon.jwt' })), 'legacy.anon.jwt', 'anon');
  eq(secretKey(envOf({ SUPABASE_SECRET_KEYS: 'not json', SUPABASE_SERVICE_ROLE_KEY: 'legacy.service.jwt' })), 'legacy.service.jwt', 'bad json');
  eq(secretKey(envOf({ SUPABASE_SECRET_KEYS: '{}', SUPABASE_SERVICE_ROLE_KEY: 'legacy.service.jwt' })), 'legacy.service.jwt', 'empty map');
});

Deno.test('a named key, else the first one in the map', () => {
  const env = envOf({ SUPABASE_SECRET_KEYS: '{"ops":"sb_secret_ops","default":"sb_secret_default"}' });
  eq(secretKey(env, 'ops'), 'sb_secret_ops', 'named');
  eq(secretKey(env), 'sb_secret_default', 'default');
  eq(secretKey(envOf({ SUPABASE_SECRET_KEYS: '{"only":"sb_secret_only"}' })), 'sb_secret_only', 'first');
  eq(secretKey(envOf({})), '', 'nothing set');
});

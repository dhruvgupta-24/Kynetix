import { assertEquals } from 'jsr:@std/assert@1';
import { attemptTimeout, failureKind, ProviderBreaker } from './provider_breaker.ts';

Deno.test('failureKind: key or credits problems skip the provider', () => {
  assertEquals(failureKind('HTTP 401 invalid_api_key'), 'auth');
  assertEquals(failureKind('HTTP 402 insufficient_credits'), 'auth');
  assertEquals(failureKind('HTTP 403 '), 'auth');
  assertEquals(failureKind('HTTP 429 rate_limited'), 'transient');
  assertEquals(failureKind('HTTP 503 '), 'transient');
  assertEquals(failureKind('upstream headers timeout'), 'transient');
  assertEquals(failureKind('HTTP 400 bad_request'), 'other');
  assertEquals(failureKind('Empty response from gemini'), 'other');
});

Deno.test('breaker opens after three failures within a minute, then closes', () => {
  let t = 0;
  const b = new ProviderBreaker(3, 60_000, 60_000, () => t);
  b.recordFailure('g:m');
  t = 10_000;
  b.recordFailure('g:m');
  assertEquals(b.isOpen('g:m'), false);
  t = 20_000;
  b.recordFailure('g:m');
  assertEquals(b.isOpen('g:m'), true);
  assertEquals(b.isOpen('other:m'), false, 'other models unaffected');
  t = 79_999;
  assertEquals(b.isOpen('g:m'), true);
  t = 80_000;
  assertEquals(b.isOpen('g:m'), false, 'cool-down over');
  b.recordFailure('g:m');
  assertEquals(b.isOpen('g:m'), false, 'counting starts again');
});

Deno.test('failures spread over more than a minute never open it', () => {
  let t = 0;
  const b = new ProviderBreaker(3, 60_000, 60_000, () => t);
  for (const at of [0, 40_000, 80_000, 120_000]) {
    t = at;
    b.recordFailure('g:m');
  }
  assertEquals(b.isOpen('g:m'), false);
});

Deno.test('a success closes it and clears the count', () => {
  let t = 0;
  const b = new ProviderBreaker(3, 60_000, 60_000, () => t);
  b.recordFailure('g:m');
  b.recordFailure('g:m');
  b.recordSuccess('g:m');
  b.recordFailure('g:m');
  assertEquals(b.isOpen('g:m'), false);
});

Deno.test('attemptTimeout keeps the chain inside one deadline', () => {
  assertEquals(attemptTimeout(55_000, 45_000, 0), 45_000);
  assertEquals(attemptTimeout(55_000, 45_000, 30_000), 25_000);
  assertEquals(attemptTimeout(55_000, 45_000, 51_500), 0, 'too close to start another');
});

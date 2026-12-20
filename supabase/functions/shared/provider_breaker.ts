// Fallback-chain guards for AI providers (kit: llm-infra, tiered fallback).
//
//  * ProviderBreaker: three 429 / 5xx / timeout failures of one model within
//    60 s open its circuit for 60 s, so later requests skip it at once instead
//    of waiting on it. In memory, per edge isolate (isolates are reused across
//    requests; a fresh one starts closed).
//  * failureKind: a 401 / 402 / 403 means the key or the credits are the
//    problem, so every model of that provider is skipped for this request.
//  * attemptTimeout: one overall deadline per request, so a chain of slow
//    providers can't outlast the app's own wait.

export type FailureKind = 'auth' | 'transient' | 'other';

export function failureKind(message: string): FailureKind {
  const status = Number(/HTTP (\d{3})/.exec(message)?.[1] ?? 0);
  if (status === 401 || status === 402 || status === 403) return 'auth';
  if (status === 429 || status >= 500) return 'transient';
  if (/timeout|timed out|abort/i.test(message)) return 'transient';
  return 'other';
}

export class ProviderBreaker {
  private readonly failures = new Map<string, number[]>();
  private readonly openUntil = new Map<string, number>();

  constructor(
    private readonly threshold = 3,
    private readonly windowMs = 60_000,
    private readonly coolMs = 60_000,
    private readonly now: () => number = () => Date.now(),
  ) {}

  isOpen(key: string): boolean {
    const until = this.openUntil.get(key);
    if (until === undefined) return false;
    if (this.now() >= until) {
      this.openUntil.delete(key);
      this.failures.delete(key);
      return false;
    }
    return true;
  }

  recordFailure(key: string): void {
    const t = this.now();
    const recent = (this.failures.get(key) ?? []).filter((x) => t - x < this.windowMs);
    recent.push(t);
    this.failures.set(key, recent);
    if (recent.length >= this.threshold) this.openUntil.set(key, t + this.coolMs);
  }

  recordSuccess(key: string): void {
    this.failures.delete(key);
    this.openUntil.delete(key);
  }
}

/** Time left for the next attempt, capped at [perAttemptMs]; 0 when the
 *  request's deadline is too close to start another one. */
export function attemptTimeout(deadlineMs: number, perAttemptMs: number, nowMs: number, minMs = 4_000): number {
  const left = deadlineMs - nowMs;
  return left < minMs ? 0 : Math.min(perAttemptMs, left);
}

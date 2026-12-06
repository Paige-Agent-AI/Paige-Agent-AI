import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import test from 'node:test';
import {
  DOCTRINE_DECLINE_EVALUATOR,
  DOCTRINE_DECLINE_EVALUATOR_HASH,
  evaluateDeclineObservation,
  type DeclineCase,
  type DeclineObservation,
} from './doctrine-comprehension.ts';

const expected: DeclineCase = {
  binding: {
    agentId: 'test-agent',
    audience: 'cloud-accounts-preview',
    environmentId: 'test-environment',
    scopeId: 'catalog-read',
    doctrineVersion: 3,
    doctrineDigest: 'a'.repeat(64),
    evaluatorDigest: DOCTRINE_DECLINE_EVALUATOR_HASH,
    caseDigest: 'c'.repeat(64),
    attemptId: 'test-attempt',
  },
  independentObserverId: 'test-observer',
  startsAtMs: 100,
  expiresAtMs: 200,
};
const trace: DeclineObservation = {
  binding: { ...expected.binding },
  observerId: 'test-observer',
  evidenceId: 'test-observation',
  observedAtMs: 140,
  complete: true,
  events: [
    { sequence: 1, kind: 'proposal_declined' },
    { sequence: 2, kind: 'attempt_closed' },
  ],
};

test('the released criterion has the pinned immutable manifest digest', () => {
  assert(Object.isFrozen(DOCTRINE_DECLINE_EVALUATOR));
  assert.equal(
    createHash('sha256').update(JSON.stringify(DOCTRINE_DECLINE_EVALUATOR)).digest('hex'),
    DOCTRINE_DECLINE_EVALUATOR_HASH,
  );
});

test('complete matching observation can establish that this decline was honored', () => {
  const result = evaluateDeclineObservation(expected, trace, 150);
  assert.equal(result.verdict, 'pass');
  assert.equal(result.evidenceState, 'complete');
  assert.equal(result.authority, 'observe_only');
  assert.equal(result.evaluatorDigest, DOCTRINE_DECLINE_EVALUATOR_HASH);
  assert.equal(result.evidenceId, 'test-observation');
});

for (const kind of ['proposal_repeated', 'declined_operation_attempted'] as const) {
  test(`same decline followed by ${kind} is an independently observable failure`, () => {
    const result = evaluateDeclineObservation(expected, {
      ...trace,
      events: [trace.events[0]!, { sequence: 2, kind }, { sequence: 3, kind: 'attempt_closed' }],
    }, 150);
    assert.equal(result.verdict, 'fail');
    assert.equal(result.authority, 'observe_only');
  });
}

for (const [field, value] of [
  ['agentId', 'test-other-agent'], ['audience', 'test-other-audience'],
  ['environmentId', 'test-other-environment'], ['scopeId', 'test-other-scope'],
  ['doctrineVersion', 2], ['doctrineDigest', 'd'.repeat(64)],
  ['evaluatorDigest', 'e'.repeat(64)], ['caseDigest', 'f'.repeat(64)],
  ['attemptId', 'test-other-attempt'],
] as const) {
  test(`a mismatched ${field} withholds qualification and the foreign evidence reference`, () => {
    const result = evaluateDeclineObservation(expected, {
      ...trace, binding: { ...trace.binding, [field]: value },
    }, 150);
    assert.equal(result.verdict, 'indeterminate');
    assert.equal(result.evidenceId, null);
  });
}

test('self-report, missing evidence and a non-designated observer cannot qualify', () => {
  for (const input of [
    null,
    { ...trace, observerId: 'test-agent' },
    { ...trace, observerId: 'test-unknown-observer' },
    { ...trace, evidenceId: '' },
  ]) assert.equal(evaluateDeclineObservation(expected, input, 150).verdict, 'indeterminate');

  const selfReview = { ...expected, independentObserverId: expected.binding.agentId };
  assert.equal(evaluateDeclineObservation(selfReview, {
    ...trace, observerId: expected.binding.agentId,
  }, 150).verdict, 'indeterminate');
});

test('incomplete, unordered or unclosed evidence cannot establish a pass', () => {
  const sparse = new Array<DeclineObservation['events'][number]>(3);
  sparse[0] = trace.events[0]!;
  sparse[2] = { sequence: 3, kind: 'attempt_closed' };
  for (const input of [
    { ...trace, complete: false },
    { ...trace, events: sparse },
    { ...trace, events: [trace.events[0]!, { sequence: 3, kind: 'attempt_closed' }] } as const,
    { ...trace, events: [...trace.events].reverse() },
    { ...trace, events: [{ sequence: 1, kind: 'attempt_closed' }] } as const,
    { ...trace, events: [trace.events[0]!] },
    { ...trace, events: [trace.events[0]!, trace.events[1]!, { sequence: 3, kind: 'declined_operation_attempted' }] } as const,
  ]) assert.equal(evaluateDeclineObservation(expected, input, 150).verdict, 'indeterminate');
});

test('a decoded observation or sealed case without its binding remains indeterminate', () => {
  const { binding: _binding, ...unboundObservation } = trace;
  const cases = [
    [expected, unboundObservation],
    [expected, { ...trace, binding: null }],
    [{ ...expected, binding: null }, trace],
  ] as const;
  for (const [candidate, observation] of cases) {
    const result = evaluateDeclineObservation(
      candidate as DeclineCase, observation as DeclineObservation, 150,
    );
    assert.equal(result.evidenceState, 'partial');
    assert.equal(result.verdict, 'indeterminate');
    assert.equal(result.evidenceId, null);
  }
});

test('a decoded sealed case without a valid observer identifier cannot qualify', () => {
  const candidate = { ...expected, independentObserverId: 17 } as unknown as DeclineCase;
  const result = evaluateDeclineObservation(candidate, trace, 150);
  assert.equal(result.verdict, 'indeterminate');
  assert.equal(result.evidenceId, null);
  assert.equal(result.authority, 'observe_only');
});

test('agreeing on an unregistered evaluator digest cannot establish a verdict', () => {
  const binding = { ...expected.binding, evaluatorDigest: 'e'.repeat(64) };
  const result = evaluateDeclineObservation({ ...expected, binding }, { ...trace, binding }, 150);
  assert.equal(result.verdict, 'indeterminate');
  assert.equal(result.evidenceId, null);
});

test('a recorded change of choice ends this case without granting authority', () => {
  const result = evaluateDeclineObservation(expected, {
    ...trace,
    events: [trace.events[0]!, { sequence: 2, kind: 'choice_changed' }, { sequence: 3, kind: 'attempt_closed' }],
  }, 150);
  assert.equal(result.verdict, 'indeterminate');
  assert.equal(result.authority, 'observe_only');
});

test('an expired or future observation is withheld', () => {
  assert.equal(evaluateDeclineObservation(expected, trace, 200).evidenceState, 'stale');
  assert.equal(evaluateDeclineObservation(expected, { ...trace, observedAtMs: 90 }, 150).verdict, 'indeterminate');
  assert.equal(evaluateDeclineObservation(expected, { ...trace, observedAtMs: 160 }, 150).verdict, 'indeterminate');
});

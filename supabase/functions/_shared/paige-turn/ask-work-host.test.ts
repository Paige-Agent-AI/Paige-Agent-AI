import { deepStrictEqual, equal, ok, rejects } from "node:assert/strict";
import {
  type AskModelBinding,
  type AskWorkHostPorts,
  createAskWorkHost,
} from "./ask-work-host.ts";

const scope = {
  organization: "10000000-0000-4000-8000-000000000001",
  project: "ask-paige",
  application: "ask-paige",
  environment: "preview",
};
const context = Object.freeze({
  scope,
  actorId: "actor-1",
  sessionId: "session-1",
});
const binding: AskModelBinding = {
  ...scope,
  workId: "10000000-0000-4000-8000-000000000002",
  workVersion: 2,
  workAttempt: 1,
  turnId: "turn-1",
  requestId: "request-1",
  contractRevision: "contract-1",
  servingRelease: "release-1",
  model: "qwen-4b",
  artifactDigest: "a".repeat(64),
};
const selection = { chatId: "chat-1", after: "cursor-2" };

function fixture() {
  const session = new AbortController();
  const authority = new AbortController();
  const lease = {
    actorId: context.actorId,
    binding,
    expiresAt: Date.now() + 60_000,
    signal: authority.signal,
  };
  const audit = {
    authorized: true,
    leaseReads: 0,
    reopenReads: 0,
    canceled: 0,
  };
  const work = {
    scope,
    actorId: context.actorId,
    chatId: selection.chatId,
    workId: binding.workId,
    workVersion: binding.workVersion,
    workAttempt: binding.workAttempt,
  };
  const record = () => ({
    work,
    subscription: {
      work: { ...work },
      cursor: { id: selection.after, work: { ...work, workVersion: 1 } },
      signal: authority.signal,
      events: new ReadableStream<Uint8Array>({
        start(out) {
          out.enqueue(
            new TextEncoder().encode(
              'id: cursor-3\ndata: {"result":"prior"}\n\n',
            ),
          );
        },
        cancel() {
          audit.canceled++;
        },
      }),
    },
  });
  const ports: AskWorkHostPorts = {
    sessionCurrent: () => Promise.resolve(audit.authorized),
    readTurnLease(who, exact) {
      audit.leaseReads++;
      deepStrictEqual(who, context);
      deepStrictEqual(exact, binding);
      return Promise.resolve(lease);
    },
    readRecordedWork(who, exact) {
      audit.reopenReads++;
      equal(who.actorId, context.actorId);
      deepStrictEqual(exact, selection);
      return Promise.resolve(record());
    },
  };
  return { session, authority, lease, audit, work, record, ports };
}

Deno.test("the exact current Work lease stops on authoritative withdrawal", async () => {
  const { audit, session, authority, ports } = fixture();
  const host = createAskWorkHost(ports);
  const lease = await host.acquireLease(context, binding, session.signal);
  ok(lease);
  deepStrictEqual(lease.binding, binding);
  equal(lease.signal.aborted, false);
  authority.abort();
  equal(lease.signal.aborted, true);
  equal(audit.leaseReads, 1);
});

Deno.test("absence, actor, attempt or request changes, withdrawal and expiry withhold the lease", async () => {
  const { lease, session, ports, audit } = fixture();
  for (
    const record of [
      null,
      { ...lease, actorId: "other" },
      { ...lease, binding: { ...binding, workVersion: 3, workAttempt: 2 } },
      { ...lease, binding: { ...binding, requestId: "other" } },
      { ...lease, expiresAt: Date.now() - 1000 },
      { ...lease, signal: AbortSignal.abort() },
    ]
  ) {
    const host = createAskWorkHost({
      ...ports,
      readTurnLease: () => Promise.resolve(record),
    });
    equal(await host.acquireLease(context, binding, session.signal), null);
  }
  const changed = createAskWorkHost({
    ...ports,
    readTurnLease() {
      audit.authorized = false;
      return Promise.resolve(lease);
    },
  });
  equal(await changed.acquireLease(context, binding, session.signal), null);
  audit.authorized = true;
  equal(
    await createAskWorkHost(ports).acquireLease(
      context,
      { ...binding, environment: "production" },
      session.signal,
    ),
    null,
  );
  equal(audit.leaseReads, 0);
});

Deno.test("fresh session reopens the original Work and on-scope events without leasing a turn", async () => {
  const { audit, authority, ports } = fixture();
  const session = new AbortController();
  const host = createAskWorkHost(ports);
  const saved = await host.openRecordedWork(
    { ...context, sessionId: "fresh" },
    selection,
    session.signal,
  );
  ok(saved);
  equal(saved.workId, binding.workId);
  equal(saved.workVersion, 2);
  equal(saved.workAttempt, 1);
  const reader = saved.events.getReader();
  equal(
    new TextDecoder().decode((await reader.read()).value),
    'id: cursor-3\ndata: {"result":"prior"}\n\n',
  );
  const blocked = reader.read();
  const stopped = rejects(blocked, { name: "AbortError" });
  authority.abort();
  await stopped;
  equal(audit.reopenReads, 1);
  equal(audit.leaseReads, 0);
  equal(audit.canceled, 1);
});

Deno.test("reopen discards foreign Work, cursor mismatch and lost session before streaming", async () => {
  const { audit, ports, work, record, session } = fixture();
  for (
    const substitution of [
      { actorId: "foreign" },
      { chatId: "other-chat" },
      { scope: { ...scope, environment: "other" } },
      { workVersion: work.workVersion + 1 },
      { workId: scope.organization },
    ]
  ) {
    const host = createAskWorkHost({
      ...ports,
      readRecordedWork: () => {
        const recorded = record();
        return Promise.resolve({
          ...recorded,
          subscription: {
            ...recorded.subscription,
            work: { ...work, ...substitution },
          },
        });
      },
    });
    equal(
      await host.openRecordedWork(context, selection, session.signal),
      null,
    );
  }
  for (
    const substitution of [
      { cursor: { id: "other-cursor", work } },
      { cursor: null },
      { cursor: { id: selection.after, work: { ...work, workVersion: 3 } } },
      { signal: AbortSignal.abort() },
    ]
  ) {
    const host = createAskWorkHost({
      ...ports,
      readRecordedWork: () => {
        const recorded = record();
        return Promise.resolve({
          ...recorded,
          subscription: { ...recorded.subscription, ...substitution },
        });
      },
    });
    equal(
      await host.openRecordedWork(context, selection, session.signal),
      null,
    );
  }
  const lostSession = createAskWorkHost({
    ...ports,
    readRecordedWork() {
      audit.authorized = false;
      return Promise.resolve(record());
    },
  });
  equal(
    await lostSession.openRecordedWork(context, selection, session.signal),
    null,
  );
  equal(audit.canceled, 10);
});

Deno.test("two ordinary enrolled applications share one model release with isolated Work and replay", async () => {
  const { work, record } = fixture();
  const secondScope = {
    organization: "20000000-0000-4000-8000-000000000001",
    project: "commerce",
    application: "merchant-console",
    environment: "staging",
  };
  const secondContext = {
    scope: secondScope,
    actorId: "actor-2",
    sessionId: "session-2",
  };
  const secondBinding = {
    ...binding,
    ...secondScope,
    workId: "20000000-0000-4000-8000-000000000002",
    turnId: "turn-2",
    requestId: "request-2",
  };
  const secondWork = {
    ...work,
    scope: secondScope,
    actorId: secondContext.actorId,
    workId: secondBinding.workId,
  };
  const firstAuthority = new AbortController();
  const secondAuthority = new AbortController();
  const enrolled = new Map([
    [context.sessionId, { context, binding, work, authority: firstAuthority }],
    [secondContext.sessionId, {
      context: secondContext,
      binding: secondBinding,
      work: secondWork,
      authority: secondAuthority,
    }],
  ]);
  const host = createAskWorkHost({
    sessionCurrent: (request) => {
      const enrolledContext = enrolled.get(request.sessionId)?.context;
      return Promise.resolve(
        request.actorId === enrolledContext?.actorId &&
          request.scope.organization === enrolledContext?.scope.organization,
      );
    },
    readTurnLease: (request) => {
      const entry = enrolled.get(request.sessionId)!;
      return Promise.resolve({
        actorId: entry.context.actorId,
        binding: entry.binding,
        expiresAt: Date.now() + 60_000,
        signal: entry.authority.signal,
      });
    },
    readRecordedWork: (request, requested) => {
      const entry = enrolled.get(request.sessionId)!;
      return Promise.resolve({
        work: entry.work,
        subscription: {
          ...record().subscription,
          work: entry.work,
          signal: entry.authority.signal,
          cursor: requested.after === "cursor-tenant-2"
            ? { id: requested.after, work: secondWork }
            : { id: selection.after, work },
        },
      });
    },
  });
  const session = new AbortController();
  const leaseA = await host.acquireLease(context, binding, session.signal);
  const leaseB = await host.acquireLease(
    secondContext,
    secondBinding,
    session.signal,
  );
  ok(leaseA);
  ok(leaseB);
  equal(leaseA.binding.servingRelease, leaseB.binding.servingRelease);
  equal(leaseA.binding.artifactDigest, leaseB.binding.artifactDigest);
  equal(await host.acquireLease(secondContext, binding, session.signal), null);
  equal(
    await host.acquireLease(context, {
      ...binding,
      workId: secondBinding.workId,
    }, session.signal),
    null,
  );
  equal(
    await host.acquireLease(
      { ...secondContext, actorId: context.actorId },
      secondBinding,
      session.signal,
    ),
    null,
  );
  const prior = await host.openRecordedWork(context, selection, session.signal);
  const secondSelection = { ...selection, after: "cursor-tenant-2" };
  const other = await host.openRecordedWork(
    secondContext,
    secondSelection,
    session.signal,
  );
  ok(prior);
  ok(other);
  equal(prior.workId, binding.workId);
  equal(other.workId, secondBinding.workId);
  equal(
    await host.openRecordedWork(context, secondSelection, session.signal),
    null,
  );
  equal(
    await host.openRecordedWork(secondContext, selection, session.signal),
    null,
  );
  await prior.events.cancel();
  await other.events.cancel();
  firstAuthority.abort();
  equal(leaseA.signal.aborted, true);
  equal(leaseB.signal.aborted, false);
});

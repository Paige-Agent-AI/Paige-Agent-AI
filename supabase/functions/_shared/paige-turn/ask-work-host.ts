type AskScope = Readonly<{
  organization: string;
  project: string;
  application: string;
  environment: string;
}>;

export type AskWorkContext = Readonly<{
  scope: AskScope;
  actorId: string;
  sessionId: string;
}>;

type WorkAttempt = Readonly<{
  workId: string;
  workVersion: number;
  workAttempt: number;
}>;

// Same immutable binding as the explicit Cloud Model Fabric branch.
export type AskModelBinding =
  & AskScope
  & WorkAttempt
  & Readonly<{
    turnId: string;
    requestId: string;
    contractRevision: string;
    servingRelease: string;
    model: string;
    artifactDigest: string;
  }>;

type WorkLease = Readonly<{
  actorId: string;
  binding: AskModelBinding;
  expiresAt: number;
  signal: AbortSignal;
}>;

type WorkSelection = Readonly<{ chatId: string | null; after: string | null }>;

type RecordedWorkKey =
  & WorkAttempt
  & Readonly<{
    scope: AskScope;
    actorId: string;
    chatId: string;
  }>;

type RecordedWork = Readonly<{
  work: RecordedWorkKey;
  subscription: Readonly<{
    work: RecordedWorkKey;
    // Resolve this from the original durable event source. The request cursor
    // only selects an event and cannot establish its Work identity.
    cursor: Readonly<{ id: string; work: RecordedWorkKey }> | null;
    signal: AbortSignal;
    events: ReadableStream<Uint8Array>;
  }>;
}>;

export type AskWorkHostPorts = Readonly<{
  // Revalidate the existing verified Accounts session under the registered scope.
  sessionCurrent(
    context: AskWorkContext,
    signal: AbortSignal,
  ): Promise<boolean>;
  // The original protected host resolves current Accounts/Trust and Work in one
  // authority boundary, with a ready revocation signal before the lease is handed out.
  readTurnLease(
    context: AskWorkContext,
    binding: AskModelBinding,
    signal: AbortSignal,
  ): Promise<WorkLease | null>;
  // Resolve the original recorded conversation and open its scoped durable event
  // subscription without creating Work, retrying a turn, or producing events.
  readRecordedWork(
    context: AskWorkContext,
    selection: WorkSelection,
    signal: AbortSignal,
  ): Promise<RecordedWork | null>;
}>;

const scopeFields = [
  "organization",
  "project",
  "application",
  "environment",
] as const;
const bindingFields = [
  ...scopeFields,
  "workId",
  "workVersion",
  "workAttempt",
  "turnId",
  "requestId",
  "contractRevision",
  "servingRelease",
  "model",
  "artifactDigest",
] as const;
const reference = /^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$/;

function sameScope(left: AskScope, right: AskScope) {
  return scopeFields.every((field) => left[field] === right?.[field]);
}

function snapshotContext(context: AskWorkContext): AskWorkContext {
  const { organization, project, application, environment } = context.scope;
  return Object.freeze({
    scope: Object.freeze({ organization, project, application, environment }),
    actorId: context.actorId,
    sessionId: context.sessionId,
  });
}

function validAttempt(work: WorkAttempt) {
  return typeof work.workId === "string" && reference.test(work.workId) &&
    Number.isSafeInteger(work.workVersion) && work.workVersion >= 1 &&
    Number.isSafeInteger(work.workAttempt) && work.workAttempt >= 1;
}

function sameRecordedWork(
  work: RecordedWorkKey,
  observed: RecordedWorkKey | undefined,
) {
  return observed !== undefined && sameWorkIdentity(work, observed) &&
    work.workVersion === observed.workVersion &&
    work.workAttempt === observed.workAttempt;
}

function sameWorkIdentity(work: RecordedWorkKey, observed: RecordedWorkKey) {
  return sameScope(work.scope, observed.scope) &&
    work.actorId === observed.actorId && work.chatId === observed.chatId &&
    work.workId === observed.workId;
}

function permitsReplay(
  after: string | null,
  work: RecordedWorkKey,
  cursor: RecordedWork["subscription"]["cursor"],
) {
  if (after === null) return cursor === null;
  return cursor?.id === after && !!cursor.work && validAttempt(cursor.work) &&
    sameWorkIdentity(work, cursor.work) &&
    cursor.work.workVersion <= work.workVersion &&
    cursor.work.workAttempt <= work.workAttempt;
}

/** Claimed Work can lease an exact model turn. Recorded Work can only be reopened. */
export function createAskWorkHost(ports: AskWorkHostPorts) {
  async function isCurrent(context: AskWorkContext, signal: AbortSignal) {
    return !signal.aborted &&
      await ports.sessionCurrent(context, signal) === true &&
      !signal.aborted;
  }

  return {
    async acquireLease(
      context: AskWorkContext,
      selection: AskModelBinding,
      turnSignal: AbortSignal,
    ) {
      const scoped = snapshotContext(context);
      const binding = Object.freeze(Object.fromEntries(
        bindingFields.map((field) => [field, selection[field]]),
      )) as AskModelBinding;
      if (
        !sameScope(scoped.scope, binding) || !validAttempt(binding) ||
        !await isCurrent(scoped, turnSignal)
      ) return null;
      const lease = await ports.readTurnLease(scoped, binding, turnSignal);
      if (
        !lease || lease.actorId !== scoped.actorId ||
        !bindingFields.every((field) =>
          lease.binding?.[field] === binding[field]
        ) ||
        !(lease.signal instanceof AbortSignal) ||
        !Number.isSafeInteger(lease.expiresAt)
      ) return null;
      const { expiresAt, signal } = lease;
      const current = AbortSignal.any([turnSignal, signal]);
      if (
        expiresAt <= Date.now() || !await isCurrent(scoped, current) ||
        expiresAt <= Date.now()
      ) return null;
      return Object.freeze({ binding, expiresAt, signal: current });
    },

    async openRecordedWork(
      context: AskWorkContext,
      requested: WorkSelection,
      sessionSignal: AbortSignal,
    ) {
      const scoped = snapshotContext(context);
      const selection = Object.freeze({
        chatId: requested.chatId,
        after: requested.after,
      });
      if (
        [selection.chatId, selection.after].some((id) =>
          id !== null && (typeof id !== "string" || !reference.test(id))
        ) || !await isCurrent(scoped, sessionSignal)
      ) return null;
      const recorded = await ports.readRecordedWork(
        scoped,
        selection,
        sessionSignal,
      );
      if (
        !recorded || !(recorded.subscription?.events instanceof ReadableStream)
      ) {
        return null;
      }
      const { cursor, signal, events, work: observed } = recorded.subscription;
      let retained = false;
      try {
        const work = recorded.work;
        if (
          !work || !sameScope(scoped.scope, work.scope) ||
          work.actorId !== scoped.actorId ||
          typeof work.chatId !== "string" || !reference.test(work.chatId) ||
          (selection.chatId !== null && work.chatId !== selection.chatId) ||
          !validAttempt(work) || !sameRecordedWork(work, observed) ||
          !permitsReplay(selection.after, work, cursor) ||
          !(signal instanceof AbortSignal)
        ) return null;
        const { workId, workVersion, workAttempt, chatId } = work;
        const current = AbortSignal.any([sessionSignal, signal]);
        if (!await isCurrent(scoped, current)) return null;
        const guarded = events.pipeThrough(
          new TransformStream<Uint8Array, Uint8Array>({
            transform(bytes, controller) {
              current.throwIfAborted();
              controller.enqueue(bytes);
            },
          }),
          { signal: current },
        );
        retained = true;
        return Object.freeze({
          workId,
          workVersion,
          workAttempt,
          chatId,
          events: guarded,
        });
      } finally {
        if (!retained) void events.cancel().catch(() => {});
      }
    },
  };
}

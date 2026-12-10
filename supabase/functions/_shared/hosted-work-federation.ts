/**
 * ANT-183/176 — bounded delegated credential exchange for hosted PAIGE Cloud.
 *
 * SOURCE ONLY. Inert until an authorized deployment composes it behind the
 * Cloud federation port. No principal is created here, and no email match is
 * ever used to associate an account: the caller supplies an authoritative
 * binding (original user id + tenant id + application) established through
 * the governed binding store. This module only obtaining a SHORT-LIVED,
 * genuine Supabase user session for that exact bound user.
 *
 * The resulting token is a normal authenticated user JWT: original RLS,
 * auth.uid(), tenant membership and interactive execution checks apply
 * exactly as they do for a native Supabase sign-in. There is no service-role
 * bypass of original authenticated execution.
 *
 * Ports are injected; the module holds no secret and persists no token.
 */

export interface BoundHostedPrincipal {
  userId: string;
  tenantId: string;
  application: string;
}

export interface DelegatedCredential {
  token: string;
  expiresAt: number;
}

interface UserResponse {
  data: { user: { id: string; email?: string | null } | null };
  error: unknown;
}

interface LinkResponse {
  // Real supabase-js returns the one-time hash at data.user.token_hash
  // (with properties.action_link alongside); tolerate the flat shape too.
  data: {
    link?: string;
    token_hash?: string;
    email?: string;
    user?: { token_hash?: string } | null;
    properties?: { token_hash?: string } | null;
  } | null;
  error: unknown;
}

interface SessionResponse {
  data: {
    session: { access_token: string; expires_at?: number; expires_in?: number } | null;
    user: { id: string } | null;
  };
  error: unknown;
}

export interface ExchangeClients {
  // Service-role admin client: reads the bound user and creates a one-time
  // sign-in link for THAT user only.
  admin: {
    auth: {
      admin: {
        getUserById(id: string): Promise<UserResponse>;
        generateLink(params: {
          type: "magiclink";
          email: string;
          options?: { redirectTo?: string };
        }): Promise<LinkResponse>;
      };
    };
  };
  // Plain (no persisted session) client: verifies the one-time token hash
  // into a genuine short-lived user session.
  verifier: {
    auth: {
      verifyOtp(params: { token_hash: string; type: "magiclink" }): Promise<SessionResponse>;
    };
  };
}

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

/** Exchange an authoritative binding for a short-lived authenticated credential. */
export async function exchangeHostedWorkCredential(
  clients: ExchangeClients,
  principal: BoundHostedPrincipal,
  assertBound: () => Promise<boolean>,
  now: () => Date = () => new Date(),
  maxTtlSeconds = 900,
): Promise<DelegatedCredential | null> {
  if (typeof assertBound !== "function") return null;
  if (!uuid.test(principal?.userId ?? "") || !uuid.test(principal?.tenantId ?? "") ||
      typeof principal?.application !== "string" || !principal.application ||
      !Number.isInteger(maxTtlSeconds) || maxTtlSeconds < 1 || maxTtlSeconds > 900) return null;
  const current = now().getTime();
  if (!Number.isFinite(current)) return null;

  // 1. Read the exact bound user. Never derive a user from an email here.
  const user = await clients.admin.auth.admin.getUserById(principal.userId);
  if (user.error || !user.data?.user || user.data.user.id !== principal.userId ||
      typeof user.data.user.email !== "string" || !user.data.user.email) return null;

  // 2. Re-prove CURRENT binding authority immediately before minting. A
  //    previously issued binding check is not sufficient: revocation must
  //    prevent every new exchange, not just future resolutions.
  let currentlyBound = false;
  try {
    currentlyBound = await assertBound();
  } catch {
    return null;
  }
  if (!currentlyBound) return null;

  // 3. Issue a one-time sign-in link for that user, then verify it into a
  //    real user session. The token_hash is consumed immediately and never
  //    returned to the caller or logged.
  const link = await clients.admin.auth.admin.generateLink({
    type: "magiclink", email: user.data.user.email,
  });
  const tokenHash = typeof link.data?.token_hash === "string" ? link.data.token_hash
    : typeof link.data?.user?.token_hash === "string" ? link.data.user.token_hash
    : typeof link.data?.properties?.token_hash === "string" ? link.data.properties.token_hash
    : null;
  if (link.error || !tokenHash) return null;
  const session = await clients.verifier.auth.verifyOtp({
    token_hash: tokenHash, type: "magiclink",
  });
  if (session.error || !session.data?.session || !session.data.user ||
      session.data.user.id !== principal.userId ||
      typeof session.data.session.access_token !== "string" ||
      !session.data.session.access_token) return null;

  const seconds = typeof session.data.session.expires_at === "number"
    ? session.data.session.expires_at - Math.floor(current / 1000)
    : typeof session.data.session.expires_in === "number"
      ? session.data.session.expires_in
      : 0;
  if (!Number.isFinite(seconds) || seconds < 1) return null;
  const expiresAt = Math.floor(current / 1000) + Math.min(seconds, maxTtlSeconds);
  return { token: session.data.session.access_token, expiresAt };
}

import { assert, assertEquals } from "jsr:@std/assert@1";
import { exchangeHostedWorkCredential, type ExchangeClients } from "./hosted-work-federation.ts";

const userId = "22222222-2222-4222-8222-222222222222";
const tenantId = "33333333-3333-4333-8333-333333333333";
const principal = { userId, tenantId, application: "ask-paige" };
const NOW = 1_700_000_000;
const clock = () => new Date(NOW * 1000);

function clients(overrides: {
  user?: unknown;
  link?: unknown;
  session?: unknown;
} = {}): { clients: ExchangeClients; calls: string[] } {
  const calls: string[] = [];
  const user = overrides.user === undefined
    ? { data: { user: { id: userId, email: "bound@example.test" } }, error: null }
    : overrides.user;
  const link = overrides.link === undefined
    ? { data: { token_hash: "one-time-hash" }, error: null }
    : overrides.link;
  const session = overrides.session === undefined
    ? {
        data: {
          session: { access_token: "genuine-user-jwt", expires_in: 3600 },
          user: { id: userId },
        },
        error: null,
      }
    : overrides.session;
  return {
    calls,
    clients: {
      admin: {
        auth: {
          admin: {
            async getUserById(id: string) { calls.push(`user:${id}`); return user as never; },
            async generateLink(params: { email: string }) { calls.push(`link:${params.email}`); return link as never; },
          },
        },
      },
      verifier: {
        auth: {
          async verifyOtp(params: { token_hash: string }) { calls.push(`otp:${params.token_hash}`); return session as never; },
        },
      },
    },
  };
}

Deno.test("bound principal obtains a genuine short-lived user session", async () => {
  const { clients: c, calls } = clients();
  const result = await exchangeHostedWorkCredential(c, principal, async () => true, clock);
  assertEquals(result, { token: "genuine-user-jwt", expiresAt: NOW + 900 });
  assertEquals(calls, [
    `user:${userId}`,
    "link:bound@example.test",
    "otp:one-time-hash",
  ]);
});

Deno.test("email is read from the bound user, never used to select one", async () => {
  const { clients: c, calls } = clients();
  await exchangeHostedWorkCredential(c, principal, async () => true, clock);
  assert(calls[1].includes("bound@example.test"));
  assert(!calls[0].includes("@"));
});

Deno.test("absent, foreign or unverified principals fail closed", async () => {
  const bad = [
    clients({ user: { data: { user: null }, error: null } }),
    clients({ user: { data: { user: { id: "99999999-9999-4999-8999-999999999999", email: "x@y.test" } }, error: null } }),
    clients({ user: { data: { user: { id: userId } }, error: null } }),
    clients({ link: { data: null, error: new Error("no link") } }),
    clients({ session: { data: { session: null, user: { id: userId } }, error: null } }),
    clients({ session: { data: { session: { access_token: "t" }, user: { id: "99999999-9999-4999-8999-999999999999" } }, error: null } }),
    clients({ session: { data: { session: { access_token: "t", expires_in: 0 }, user: { id: userId } }, error: null } }),
  ];
  for (const fixture of bad) {
    assertEquals(await exchangeHostedWorkCredential(fixture.clients, principal, async () => true, clock), null);
  }
  assertEquals(await exchangeHostedWorkCredential(clients().clients, { ...principal, userId: "not-a-uuid" }, async () => true, clock), null);
});

Deno.test("delegation TTL is capped and cannot exceed 15 minutes", async () => {
  assertEquals(await exchangeHostedWorkCredential(clients().clients, principal, async () => true, clock, 3600), null);
  const { clients: c } = clients();
  assertEquals(await exchangeHostedWorkCredential(c, principal, async () => true, clock, 300),
    { token: "genuine-user-jwt", expiresAt: NOW + 300 });
});


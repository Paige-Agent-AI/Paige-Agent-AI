// Real-provider-SDK contract qualification (owner acceptance requirement 6).
// Uses the ACTUAL @supabase/supabase-js client — endpoint paths, request
// bodies, session parsing and persistSession:false isolation all run through
// the SDK. Only the HTTP transport is injected (Deno test workers cannot
// reach a socket server started at module scope); no mock supabase client.
import { assertEquals, assertStringIncludes } from "jsr:@std/assert@1";
import { createClient } from "npm:@supabase/supabase-js@2";
import { exchangeHostedWorkCredential, type ExchangeClients } from "./hosted-work-federation.ts";

const userId = "22222222-2222-4222-8222-222222222222";
const tenantId = "33333333-3333-4333-8333-333333333333";
const principal = { userId, tenantId, application: "ask-paige" };
const NOW = 1_700_000_000;
const clock = () => new Date(NOW * 1000);
const accessJwt = `header.${btoa(JSON.stringify({ exp: NOW + 600, sub: userId })).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "")}.signature`;
const ORIGIN = "https://contract.supabase.test";

interface Recorded { path: string; method: string; body: string }
let recorded: Recorded[] = [];
let bindingActive = true;
let verifiedCalls = 0;

async function contractFetch(input: string | URL | Request, init?: RequestInit): Promise<Response> {
  const url = typeof input === "string" ? new URL(input) : input instanceof URL ? input : new URL(input.url);
  const method = (init?.method ?? (input instanceof Request ? input.method : "GET")).toUpperCase();
  const body = typeof init?.body === "string" ? init.body : input instanceof Request ? await input.text() : "";
  recorded.push({ path: url.pathname, method, body });
  const json = (data: unknown, status = 200) =>
    new Response(JSON.stringify(data), { status, headers: { "content-type": "application/json" } });
  if (url.pathname === `/auth/v1/admin/users/${userId}`) {
    return json({ id: userId, email: "bound@example.test", app_metadata: {}, user_metadata: {} });
  }
  if (url.pathname === "/auth/v1/admin/generate_link") {
    return json({ action_link: `${ORIGIN}/verify?token_hash=one-time`, email: "bound@example.test", token_hash: "one-time-hash" });
  }
  if (url.pathname === "/auth/v1/verify") {
    verifiedCalls++;
    return json({
      access_token: accessJwt,
      token_type: "bearer",
      expires_in: 600,
      expires_at: NOW + 600,
      refresh_token: "refresh-token-must-not-escape",
      user: { id: userId, email: "bound@example.test", app_metadata: {}, user_metadata: {} },
    });
  }
  return json({ error: "unexpected_path" }, 404);
}

function sdkClients(): ExchangeClients {
  const options = {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: { fetch: contractFetch as never },
  };
  const admin = createClient(ORIGIN, "service-role-key", options);
  const verifier = createClient(ORIGIN, "publishable-key", options);
  return { admin, verifier } as unknown as ExchangeClients;
}

async function assertCurrentBinding(): Promise<boolean> {
  return bindingActive;
}

Deno.test("real supabase-js SDK: bound exchange, session isolation, no refresh escape", async () => {
  recorded = [];
  verifiedCalls = 0;
  bindingActive = true;
  const result = await exchangeHostedWorkCredential(sdkClients(), principal, assertCurrentBinding, clock, 600);
  assertEquals(result?.token, accessJwt);
  assertEquals(result?.expiresAt, NOW + 600);
  const paths = recorded.map(r => `${r.method} ${r.path}`);
  assertStringIncludes(paths.join(","), `GET /auth/v1/admin/users/${userId}`);
  assertStringIncludes(paths.join(","), "POST /auth/v1/admin/generate_link");
  assertStringIncludes(paths.join(","), "POST /auth/v1/verify");
  assertEquals(verifiedCalls, 1);
  const link = recorded.find(r => r.path === "/auth/v1/admin/generate_link")!;
  assertStringIncludes(link.body, "bound@example.test");
  const verify = recorded.find(r => r.path === "/auth/v1/verify")!;
  assertStringIncludes(verify.body, "one-time-hash");
  // The SDK returned a refresh token; the exchange never exposes or holds it.
  assertEquals(Object.keys(result!).sort(), ["expiresAt", "token"]);
});

Deno.test("real supabase-js SDK: revocation before exchange prevents the verify call", async () => {
  recorded = [];
  verifiedCalls = 0;
  bindingActive = false;
  const result = await exchangeHostedWorkCredential(sdkClients(), principal, assertCurrentBinding, clock, 600);
  assertEquals(result, null);
  assertEquals(verifiedCalls, 0);
  assertEquals(recorded.some(r => r.path === "/auth/v1/admin/generate_link"), false);
});

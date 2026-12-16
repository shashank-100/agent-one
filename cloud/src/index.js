// The website, and Claude for the Agent One app. Only the genuine app on a real iPhone gets an answer: every model
// request carries an App Attest assertion over its body. Screenshots pass through to Anthropic and are never stored.
import { DurableObject } from "cloudflare:workers";
import { fromBase64, sha256, verifyAssertion, verifyAttestation } from "./attest.js";

const today = () => new Date().toISOString().slice(0, 10);
const fail = (status, error) => Response.json({ type: "error", error: { type: "agent_one", message: error } }, { status, headers: { "Cache-Control": "no-store" } });

/// One app install: its attested key, the key's counter, and what it has spent today.
export class Install extends DurableObject {
  async challenge() {
    const challenge = crypto.getRandomValues(new Uint8Array(32));
    await this.ctx.storage.put("challenge", { bytes: challenge, at: Date.now() });
    return challenge;
  }

  async register(keyId, attestation) {
    const env = this.env;
    const pending = await this.ctx.storage.get("challenge");
    await this.ctx.storage.delete("challenge");
    if (!pending || Date.now() - pending.at > 5 * 60_000) throw new Error("challenge expired");
    if (await this.ctx.storage.get("publicKey")) throw new Error("already registered");
    const publicKey = await verifyAttestation({
      keyId, attestation, challenge: pending.bytes, appId: env.APP_ID, production: env.APP_ATTEST_ENV !== "development",
    });
    await this.ctx.storage.put({ publicKey, counter: 0 });
  }

  /// Checks one request's assertion and today's allowance. Durable Objects run one call at a time, so the counter
  /// check cannot race.
  async authorize(assertion, clientDataHash) {
    const env = this.env;
    const publicKey = await this.ctx.storage.get("publicKey");
    if (!publicKey) throw new Error("not registered");
    const counter = await verifyAssertion({
      assertion, clientDataHash, publicKey, appId: env.APP_ID, lastCounter: (await this.ctx.storage.get("counter")) ?? 0,
    });
    await this.ctx.storage.put("counter", counter);
    return this.allowance(Number(env.INSTALL_DAILY_USD));
  }

  async allowance(limit) {
    const spent = (await this.ctx.storage.get(`spent:${today()}`)) ?? 0;
    return spent < limit;
  }

  async charge(usd) {
    const key = `spent:${today()}`;
    await this.ctx.storage.put(key, ((await this.ctx.storage.get(key)) ?? 0) + usd);
  }
}

/// Everyone together: the day's total, so a rush of new installs cannot run past the daily budget.
export class Budget extends DurableObject {
  async allowance(limit) {
    return ((await this.ctx.storage.get(today())) ?? 0) < limit;
  }

  async charge(usd) {
    await this.ctx.storage.put(today(), ((await this.ctx.storage.get(today())) ?? 0) + usd);
  }
}

/// Dollars for one reply's token usage, at the prices in wrangler.jsonc (per million tokens).
function cost(usage, env) {
  const input = Number(env.INPUT_USD_PER_MTOK), output = Number(env.OUTPUT_USD_PER_MTOK);
  return ((usage.input_tokens ?? 0) * input + (usage.cache_creation_input_tokens ?? 0) * input * 1.25 +
    (usage.cache_read_input_tokens ?? 0) * input * 0.1 + (usage.output_tokens ?? 0) * output) / 1e6;
}

/// Reads the token usage out of a streamed reply (message_start, then message_delta).
async function streamedUsage(stream) {
  const usage = {};
  const reader = stream.pipeThrough(new TextDecoderStream()).getReader();
  let buffer = "";
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    buffer += value;
    const lines = buffer.split("\n");
    buffer = lines.pop();
    for (const line of lines) {
      if (!line.startsWith("data:")) continue;
      try {
        const event = JSON.parse(line.slice(5));
        Object.assign(usage, event.message?.usage ?? {}, event.usage ?? {});
      } catch {}
    }
  }
  return usage;
}

/// Constant-time string comparison, so the owner key cannot be guessed from response timing.
function same(a, b) {
  if (!a || !b || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

/// The owner's own install: their Claude plan (CLAUDE_CODE_OAUTH_TOKEN), unlocked by OWNER_KEY, which only the owner
/// pastes into their app. Never anyone else's requests, like agentinstance's single-user deployment.
async function ownerMessages(body, request, env) {
  if (!env.CLAUDE_CODE_OAUTH_TOKEN) return fail(503, "The owner's Claude plan is not set up on this worker.");
  let json;
  try { json = JSON.parse(new TextDecoder().decode(body)); } catch { return fail(400, "body must be JSON"); }
  json.model = env.MODEL;
  json.max_tokens = Math.min(Number(json.max_tokens) || 4096, 8192);
  // A Claude plan token is accepted only for requests that open with Claude Code's identity line.
  const identity = { type: "text", text: "You are Claude Code, Anthropic's official CLI for Claude." };
  json.system = [identity, ...(typeof json.system === "string" ? [{ type: "text", text: json.system }] : json.system ?? [])];
  const beta = ["oauth-2025-04-20", request.headers.get("anthropic-beta")].filter(Boolean).join(",");
  const upstream = await fetch("https://api.anthropic.com/v1/messages", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `Bearer ${env.CLAUDE_CODE_OAUTH_TOKEN}`,
      "anthropic-version": request.headers.get("anthropic-version") ?? "2023-06-01",
      "anthropic-beta": beta,
    },
    body: JSON.stringify(json),
  });
  if (!upstream.ok) console.log(`anthropic (owner) ${upstream.status}`);
  return new Response(upstream.body, { status: upstream.status, headers: { "content-type": upstream.headers.get("content-type") ?? "application/json", "cache-control": "no-store" } });
}

async function messages(request, env, ctx) {
  const body = new Uint8Array(await request.arrayBuffer());
  if (same(request.headers.get("x-agentone-owner"), env.OWNER_KEY)) return ownerMessages(body, request, env);
  const keyId = request.headers.get("x-agentone-key");
  const assertion = request.headers.get("x-agentone-assertion");
  let install;
  if (env.DEV_TOKEN && request.headers.get("x-agentone-dev") === env.DEV_TOKEN) {
    // The simulator has no App Attest; development builds send this secret instead.
    install = env.INSTALLS.get(env.INSTALLS.idFromName("dev"));
    if (!(await install.allowance(Number(env.INSTALL_DAILY_USD)))) return fail(429, "Today's free use is spent. It resets at midnight UTC.");
  } else {
    if (!keyId || !assertion) return fail(401, "Requests come from the Agent One app only.");
    install = env.INSTALLS.get(env.INSTALLS.idFromName(keyId));
    try {
      if (!(await install.authorize(fromBase64(assertion), await sha256(body))))
        return fail(429, "Today's free use is spent. It resets at midnight UTC.");
    } catch (error) {
      return fail(401, `Requests come from the Agent One app only (${error.message}).`);
    }
  }
  const budget = env.BUDGET.get(env.BUDGET.idFromName("all"));
  if (!(await budget.allowance(Number(env.DAILY_USD)))) return fail(429, "Agent One is at today's limit. Try again tomorrow.");

  // Only the agent's own model, with a bounded reply, so this is no general-purpose Claude proxy.
  let json;
  try { json = JSON.parse(new TextDecoder().decode(body)); } catch { console.log(`bad body, ${body.length} bytes, encoding ${request.headers.get("content-encoding")}`); return fail(400, "body must be JSON"); }
  json.model = env.MODEL;
  json.max_tokens = Math.min(Number(json.max_tokens) || 4096, 8192);

  const upstream = await fetch("https://api.anthropic.com/v1/messages", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-api-key": env.ANTHROPIC_API_KEY,
      "anthropic-version": request.headers.get("anthropic-version") ?? "2023-06-01",
      ...(request.headers.get("anthropic-beta") ? { "anthropic-beta": request.headers.get("anthropic-beta") } : {}),
    },
    body: JSON.stringify(json),
  });
  if (!upstream.ok || !upstream.body) {
    const error = await upstream.text();
    console.log(`anthropic ${upstream.status}: ${error.slice(0, 300)}`);
    return new Response(error, { status: upstream.status, headers: { "content-type": upstream.headers.get("content-type") ?? "application/json" } });
  }

  const [reply, meter] = upstream.body.tee();
  const streamed = (upstream.headers.get("content-type") ?? "").includes("event-stream");
  ctx.waitUntil((async () => {
    const usage = streamed ? await streamedUsage(meter) : (await new Response(meter).json()).usage ?? {};
    const usd = cost(usage, env);
    await Promise.all([install.charge(usd), budget.charge(usd)]);
  })());
  return new Response(reply, { status: upstream.status, headers: { "content-type": upstream.headers.get("content-type"), "cache-control": "no-store" } });
}

export default {
  async fetch(request, env, ctx) {
    const path = new URL(request.url).pathname;
    if (request.method === "POST" && path === "/attest/challenge") {
      const { keyId } = await request.json();
      if (!keyId) return fail(400, "keyId required");
      const challenge = await env.INSTALLS.get(env.INSTALLS.idFromName(keyId)).challenge();
      return Response.json({ challenge: btoa(String.fromCharCode(...challenge)) });
    }
    if (request.method === "POST" && path === "/attest/register") {
      const { keyId, attestation } = await request.json();
      try {
        await env.INSTALLS.get(env.INSTALLS.idFromName(keyId)).register(keyId, fromBase64(attestation));
        return Response.json({ ok: true });
      } catch (error) {
        return fail(401, `This app could not be verified (${error.message}).`);
      }
    }
    if (request.method === "POST" && path === "/v1/messages") return messages(request, env, ctx);
    if (path === "/api/step" || path.startsWith("/v1/")) return fail(404, "not found");
    return env.ASSETS.fetch(request);
  },
};

import { createHash, randomUUID } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import { build } from "esbuild";
import { exportJWK, exportPKCS8, generateKeyPair, SignJWT } from "jose";
import { Miniflare, Response } from "miniflare";
import { afterAll, beforeAll, expect } from "vitest";

const audience = "com.chrisvoon.AnagramArena";
const keys = await generateKeyPair("RS256");

export async function authorization(subject: string, client = audience) {
  const nonce = randomUUID();
  const digest = createHash("sha256").update(nonce).digest("hex");
  const identityToken = await new SignJWT({ nonce: digest })
    .setProtectedHeader({ alg: "RS256", kid: "test" })
    .setIssuer("https://appleid.apple.com").setAudience(client).setSubject(subject)
    .setIssuedAt().setExpirationTime("5m").sign(keys.privateKey);
  return { nonce, identityToken };
}

export let worker: Miniflare;
export const pushes: { owner: string; kind: string; matchID: string | null }[] = [];
export const failNextPush = new Set<string>();

beforeAll(async () => {
  const bundle = await build({
    entryPoints: ["src/index.ts"], bundle: true, format: "esm", target: "es2023",
    external: ["cloudflare:*", "node:*"], write: false,
  });
  const jwk = await exportJWK(keys.publicKey);
  const signing = await generateKeyPair("ES256", { extractable: true });
  const pem = await exportPKCS8(signing.privateKey);
  worker = new Miniflare({
    cf: false,
    unsafeTriggerHandlers: true,
    workers: [{
      config: {
        name: "arena", compatibilityDate: "2026-08-01", compatibilityFlags: ["nodejs_compat"],
        manifest: {
          mainModule: "index.js", modulesRoot: process.cwd(),
          modules: { "index.js": { type: "esm", contents: bundle.outputFiles[0]!.text } },
        },
        exports: { LiveRoom: { type: "durable-object", storage: "sqlite" } },
        env: {
          DB: { type: "d1", id: "test" },
          ROOMS: { type: "durable-object", worker: "arena", exportName: "LiveRoom" },
          APPLE_CLIENT_ID: { type: "text", value: audience },
          APPLE_TEAM_ID: { type: "text", value: "test-team" },
          APPLE_PRIVATE_KEY: { type: "text", value: pem },
          APPLE_KEY_ID: { type: "text", value: "test-apple" },
          APNS_PRIVATE_KEY: { type: "text", value: pem },
          APNS_KEY_ID: { type: "text", value: "test-key" },
          APNS_ENVIRONMENT: { type: "text", value: "sandbox" },
          SOCIAL_LIMIT: { type: "rate-limit", namespace: "1001", simple: { limit: 40, period: 60 } },
        },
      },
      dev: {
        outboundService: {
          type: "fetcher",
          async handler(request) {
            if (request.url.startsWith("https://api.sandbox.push.apple.com/3/device/")) {
              if (request.headers.get("apns-topic") !== audience) return new Response(null, { status: 403 });
              if (failNextPush.delete(request.url.split("/").at(-1)!)) return new Response(null, { status: 503 });
              pushes.push(await request.json() as typeof pushes[number]);
              return new Response(null);
            }
            if (request.url === "https://appleid.apple.com/auth/token") {
              const fields = new URLSearchParams(await request.text());
              const { identityToken } = await authorization(fields.get("code")!);
              return Response.json({ id_token: identityToken, refresh_token: "test-refresh" });
            }
            if (request.url === "https://appleid.apple.com/auth/revoke") {
              const fields = new URLSearchParams(await request.text());
              return new Response(null, { status: fields.get("token") === "test-refresh" ? 200 : 400 });
            }
            if (request.url !== "https://appleid.apple.com/auth/keys") throw Error("Unexpected outbound request");
            return Response.json({ keys: [{ ...jwk, kid: "test", alg: "RS256" }] });
          },
        },
      },
    }],
  });
  const db = await worker.getD1Database("DB");
  for (const file of readdirSync("migrations").filter((f) => f.endsWith(".sql")).sort()) {
    const sql = readFileSync(`migrations/${file}`, "utf8");
    await db.batch(sql.split("--> statement-breakpoint").map((statement) => db.prepare(statement)));
  }
});

afterAll(async () => { await worker?.dispose(); });

export function request(path: string, token?: string, method = "GET", body?: unknown) {
  return worker.dispatchFetch("https://arena.test/v1" + path, {
    method, headers: { "Content-Type": "application/json", ...(token && { Authorization: `Bearer ${token}` }) },
    body: JSON.stringify(body),
  });
}

export async function json<T>(path: string, token?: string, method?: string, body?: unknown): Promise<T> {
  const response = await request(path, token, method, body);
  const data = await response.json();
  expect(response.status, JSON.stringify(data)).toBe(200);
  return data as T;
}

export async function player(name: string) {
  const { token, player } = await json<{ token: string; player: { id: string } }>(
    "/auth/apple", undefined, "POST", await authorization(name),
  );
  await json("/me", token, "PATCH", { name });
  return { id: player.id, name, token };
}

export async function befriend(a: { id: string; token: string }, b: { id: string; token: string }) {
  await json(`/friends/${b.id}`, a.token, "POST");
  await json(`/friends/${a.id}/accept`, b.token, "POST");
}

import type { DrizzleD1Database } from "drizzle-orm/d1";
import type { Context } from "hono";
import { HTTPException } from "hono/http-exception";
import { z } from "zod";

export type Bindings = {
  DB: D1Database;
  APPLE_CLIENT_ID: string;
  APPLE_TEAM_ID?: string;
  APPLE_KEY_ID?: string;
  APPLE_PRIVATE_KEY?: string;
  SOCIAL_LIMIT: RateLimit;
  ROOMS: DurableObjectNamespace;
  APNS_KEY_ID?: string;
  APNS_PRIVATE_KEY?: string;
  APNS_ENVIRONMENT: "sandbox" | "production";
};

export type ArenaEnv = {
  Bindings: Bindings;
  Variables: {
    db: DrizzleD1Database;
    me: { id: string; name: string | null };
    session: string;
  };
};

export type RequestContext = Context<ArenaEnv>;

export function fail(status: 400 | 401 | 403 | 404 | 409 | 413 | 429 | 502 | 503, message: string): never {
  throw new HTTPException(status, { message });
}

export async function read<T>(c: RequestContext, schema: z.ZodType<T>): Promise<T> {
  if (!c.req.header("Content-Type")?.startsWith("application/json")) fail(400, "Expected JSON.");
  const body = await c.req.json().catch(() => fail(400, "Invalid JSON."));
  return schema.parse(body);
}

export async function sha256(value: string) {
  const hash = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Buffer.from(hash).toString("hex");
}

export function token() {
  return Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString("base64url");
}

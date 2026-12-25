import { and, eq, gt, lt } from "drizzle-orm";
import { Hono, type MiddlewareHandler } from "hono";
import { createRemoteJWKSet, importPKCS8, jwtVerify, SignJWT } from "jose";
import { z } from "zod";
import { nonces, sessions, users } from "./db";
import { type ArenaEnv, type RequestContext, fail, read, sha256, token } from "./http";

const apple = "https://appleid.apple.com";
const keys = createRemoteJWKSet(new URL("/auth/keys", apple));
const credentials = z.object({ identityToken: z.string().max(8192), nonce: z.uuid() });
const lifetime = 30 * 86_400_000;

async function verify(c: RequestContext, input: z.infer<typeof credentials>) {
  const { payload } = await jwtVerify(input.identityToken, keys, {
    issuer: apple, audience: c.env.APPLE_CLIENT_ID, algorithms: ["RS256"],
    requiredClaims: ["exp", "iat", "sub", "nonce"], maxTokenAge: "5 minutes",
  }).catch(() => fail(401, "Could not verify your Apple sign-in."));
  const digest = await sha256(input.nonce);
  if (!payload.sub || payload.nonce !== digest) fail(401, "Invalid sign-in request.");
  // The same Apple authorization must not mint another session after logout.
  const consumed = await c.var.db.insert(nonces).values({ digest, expires: payload.exp! * 1000 })
    .onConflictDoNothing().returning();
  if (!consumed.length) fail(401, "Sign in again.");
  return payload.sub;
}

export const authenticate: MiddlewareHandler<ArenaEnv> = async (c, next) => {
  const bearer = c.req.header("Authorization")?.match(/^Bearer ([\w-]{43})$/)?.[1];
  if (!bearer) fail(401, "Sign in to continue.");
  const digest = await sha256(bearer);
  const me = await c.var.db.select({ id: users.id, name: users.name }).from(sessions)
    .innerJoin(users, eq(users.id, sessions.user))
    .where(and(eq(sessions.digest, digest), gt(sessions.expires, Date.now()))).get();
  if (!me) fail(401, "Your session expired. Sign in again.");
  c.set("me", me);
  c.set("session", digest);
  await next();
};

export const auth = new Hono<ArenaEnv>();

auth.post("/auth/apple", async (c) => {
  const appleID = await verify(c, await read(c, credentials));
  const db = c.var.db;
  await db.insert(users).values({ id: crypto.randomUUID(), appleID }).onConflictDoNothing();
  const player = await db.select({ id: users.id, name: users.name }).from(users)
    .where(eq(users.appleID, appleID)).get();
  if (!player) fail(409, "Try signing in again.");
  const bearer = token();
  await db.batch([
    db.delete(nonces).where(lt(nonces.expires, Date.now())),
    db.delete(sessions).where(lt(sessions.expires, Date.now())),
    db.insert(sessions).values({ digest: await sha256(bearer), user: player.id, expires: Date.now() + lifetime }),
  ]);
  return c.json({ token: bearer, player });
});

auth.use("*", authenticate);
auth.get("/me", (c) => c.json(c.var.me));
auth.patch("/me", async (c) => {
  const { name } = await read(c, z.object({ name: z.string().regex(/^[a-zA-Z0-9_]{3,20}$/).toLowerCase() }));
  // Use a single canonical spelling for uniqueness and prefix searches.
  const changed = await c.env.DB.prepare("UPDATE OR IGNORE users SET name = ? WHERE id = ? RETURNING id, name")
    .bind(name, c.var.me.id).first();
  if (!changed) fail(409, "That username is taken.");
  return c.json(changed);
});

auth.post("/auth/refresh", async (c) => {
  await c.var.db.update(sessions).set({ expires: Date.now() + lifetime }).where(eq(sessions.digest, c.var.session));
  return c.json(c.var.me);
});

auth.post("/auth/logout", async (c) => {
  await c.var.db.delete(sessions).where(eq(sessions.digest, c.var.session));
  return c.json({ ok: true });
});

auth.delete("/me", async (c) => {
  const input = await read(c, credentials.extend({ code: z.string().min(1).max(4096) }));
  const appleID = await verify(c, input);
  const { APPLE_TEAM_ID: team, APPLE_KEY_ID: kid, APPLE_PRIVATE_KEY: pem, APPLE_CLIENT_ID: client } = c.env;
  if (!team || !kid || !pem) fail(503, "Apple account revocation isn't configured.");
  const owner = and(eq(users.id, c.var.me.id), eq(users.appleID, appleID));
  if (!await c.var.db.select({ id: users.id }).from(users).where(owner).get()) {
    fail(403, "Use the same Apple Account.");
  }
  const key = await importPKCS8(pem.replaceAll("\\n", "\n"), "ES256");
  const secret = await new SignJWT({}).setProtectedHeader({ alg: "ES256", kid })
    .setIssuer(team).setAudience(apple).setSubject(client).setIssuedAt().setExpirationTime("5m").sign(key);
  const post = (path: string, fields: Record<string, string>) => fetch(`${apple}/auth/${path}`, {
    method: "POST", body: new URLSearchParams({ client_id: client, client_secret: secret, ...fields }),
  });
  const response = await post("token", { grant_type: "authorization_code", code: input.code });
  if (!response.ok) fail(502, "Apple couldn't confirm account deletion.");
  const { refresh_token, id_token } = await response.json<{ refresh_token: string; id_token: string }>();
  const { payload } = await jwtVerify(id_token, keys, { issuer: apple, audience: client, algorithms: ["RS256"] });
  if (payload.sub !== appleID || !refresh_token) fail(403, "Use the same Apple Account.");
  const revoked = await post("revoke", { token: refresh_token, token_type_hint: "refresh_token" });
  if (!revoked.ok) fail(502, "Apple couldn't revoke access. Try again.");
  const db = c.env.DB, id = c.var.me.id;
  // A completed comparison is also the surviving player's history. Keep it
  // without the deleted profile, but never keep an unrevealed round or match
  // a new opponent with a deleted player. Give each closure its own cursor.
  await db.batch([
    db.prepare("DELETE FROM users WHERE id = ? AND appleID = ?").bind(id, appleID),
    db.prepare(`DELETE FROM matches WHERE (host = ?1 OR guest = ?1) AND
      (guest IS NULL OR NOT EXISTS (SELECT 1 FROM users WHERE id IN (matches.host, matches.guest)))`).bind(id),
    db.prepare(`DELETE FROM results WHERE owner = ?1 AND matchID IN
      (SELECT id FROM matches WHERE (host = ?1 OR guest = ?1) AND completed IS NULL)`).bind(id),
    db.prepare(`WITH closing AS MATERIALIZED (
      SELECT id, (SELECT MAX(revision) FROM matches) + ROW_NUMBER() OVER (ORDER BY id) AS next
      FROM matches WHERE (host = ?1 OR guest = ?1) AND completed IS NULL AND declined = 0
    ) UPDATE matches SET declined = 1, revision = closing.next FROM closing WHERE matches.id = closing.id`).bind(id),
  ]);
  return c.json({ ok: true });
});

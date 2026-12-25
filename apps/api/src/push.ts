import { and, eq } from "drizzle-orm";
import { Hono } from "hono";
import { importPKCS8, SignJWT } from "jose";
import { z } from "zod";
import { devices } from "./db";
import { type ArenaEnv, type Bindings, type RequestContext, read } from "./http";

const messages = {
  request: "sent you a friend request.",
  accepted: "accepted your friend request.",
  invitation: "challenged you to a game.",
  live: "invited you to a live game.",
  joined: "accepted your invitation.",
  matched: "is your new opponent.",
  submitted: "finished a round. It's your turn to play.",
  completed: "finished your game. Results are ready.",
  declined: "declined your challenge.",
  cancelled: "cancelled your live game.",
};
type Kind = keyof typeof messages;
type Delivery = {
  id: string; owner: string; token: string; kind: Kind; name: string;
  matchID: string | null; attempts: number;
};

export const registrations = new Hono<ArenaEnv>();
const registration = z.object({ token: z.string().regex(/^[a-f0-9]{32,512}$/) });

registrations.put("/", async (c) => {
  const { token } = await read(c, registration);
  const binding = { owner: c.var.me.id, session: c.var.session };
  await c.var.db.insert(devices).values({ token, ...binding })
    .onConflictDoUpdate({ target: devices.token, set: binding });
  return c.json({ ok: true });
});

registrations.delete("/", async (c) => {
  const { token } = await read(c, registration);
  await c.var.db.delete(devices).where(and(eq(devices.token, token), eq(devices.session, c.var.session)));
  return c.json({ ok: true });
});

// Place directly after the conditional write in the same D1 batch. A retry
// that changed no rows must not generate a second notification.
export function notify(c: RequestContext, owner: string, kind: Kind, matchID?: string) {
  return c.env.DB.prepare(`INSERT INTO notification_outbox (id, token, owner, actor, kind, matchID)
    SELECT ?, token, owner, ?, ?, ? FROM devices WHERE owner = ? AND changes() > 0`)
    .bind(crypto.randomUUID(), c.var.me.id, kind, matchID ?? null, owner);
}

let cached: { token: string; until: number; kid: string } | undefined;
async function providerToken(team: string, kid: string, pem: string) {
  if (cached && cached.kid === kid && cached.until > Date.now()) return cached.token;
  const key = await importPKCS8(pem.replaceAll("\\n", "\n"), "ES256");
  const token = await new SignJWT({}).setProtectedHeader({ alg: "ES256", kid })
    .setIssuer(team).setIssuedAt().sign(key);
  cached = { token, kid, until: Date.now() + 45 * 60_000 };
  return token;
}

export function dispatch(c: RequestContext) {
  c.executionCtx.waitUntil(deliver(c.env));
}

export async function deliver(env: Bindings) {
  const { DB: db, APPLE_TEAM_ID: team, APNS_KEY_ID: kid, APNS_PRIVATE_KEY: pem } = env;
  if (!team || !kid || !pem) return;
  const now = Date.now();
  // Claim for one minute. Only send to a device still registered for the
  // intended user, with an active session and no intervening block.
  const batch = await db.prepare(`UPDATE notification_outbox SET attempts = attempts + 1, retryAt = ?
    WHERE rowid IN (SELECT rowid FROM notification_outbox WHERE retryAt <= ? ORDER BY retryAt LIMIT 16)
    RETURNING id, token, owner, kind, matchID, attempts, actor`).bind(now + 60_000, now).all<Delivery & { actor: string }>();
  if (!batch.results.length) return;
  const jwt = await providerToken(team, kid, pem);
  const host = env.APNS_ENVIRONMENT === "production" ? "api.push.apple.com" : "api.sandbox.push.apple.com";
  for (const item of batch.results) {
    const { id, token, owner, actor, kind, matchID, attempts } = item;
    const remove = db.prepare("DELETE FROM notification_outbox WHERE id = ? AND token = ?").bind(id, token);
    const sender = await db.prepare(`SELECT name FROM users WHERE id = ?
      AND EXISTS (SELECT 1 FROM devices d JOIN sessions s ON s.digest = d.session
        WHERE d.token = ? AND d.owner = ? AND s.expires > ?)
      AND NOT EXISTS (SELECT 1 FROM blocks WHERE (owner = ? AND target = ?) OR (owner = ? AND target = ?))`)
      .bind(actor, token, owner, now, actor, owner, owner, actor).first<{ name: string }>();
    if (!sender) { await remove.run(); continue; }
    const response = await fetch(`https://${host}/3/device/${token}`, {
      method: "POST",
      headers: {
        authorization: "bearer " + jwt, "apns-topic": env.APPLE_CLIENT_ID,
        "apns-id": id, "apns-push-type": "alert", "apns-priority": "10",
        "apns-expiration": kind === "live" ? "0" : String(Math.floor(now / 1000) + 86_400),
      },
      body: JSON.stringify({
        aps: { alert: { title: "Anagram Arena", body: `${sender.name} ${messages[kind]}` }, sound: "default" },
        owner, kind, matchID,
      }),
    }).catch(() => null);
    if (response?.status === 410 || (response?.status === 400 &&
        (await response.json<{ reason: string }>()).reason === "BadDeviceToken")) {
      await db.prepare("DELETE FROM devices WHERE token = ? AND owner = ?").bind(token, owner).run();
    }
    if (response?.ok || attempts >= 6 || kind === "live") await remove.run();
    else await db.prepare("UPDATE notification_outbox SET retryAt = ? WHERE id = ? AND token = ?")
      .bind(now + 60_000 * 2 ** (attempts - 1), id, token).run();
  }
}

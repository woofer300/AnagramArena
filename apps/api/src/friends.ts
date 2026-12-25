import { and, eq } from "drizzle-orm";
import { Hono } from "hono";
import { z } from "zod";
import { blocks, friendships, links, users, withdraw } from "./db";
import { type ArenaEnv, type RequestContext, fail, token } from "./http";
import { dispatch, notify } from "./push";

export const friends = new Hono<ArenaEnv>();
export const pair = (a: string, b: string) => [a, b].sort().join(":");

function target(c: RequestContext) {
  const id = z.uuid().parse(c.req.param("id"));
  if (id === c.var.me.id) fail(400, "Choose another player.");
  return id;
}

export async function limit(c: RequestContext, operation: string) {
  const { success } = await c.env.SOCIAL_LIMIT.limit({ key: `${operation}:${c.var.me.id}` });
  if (!success) fail(429, "Try again in a minute.");
}

const visible = `u.id <> ?1 AND u.name IS NOT NULL AND NOT EXISTS
  (SELECT 1 FROM blocks WHERE (owner = ?1 AND target = u.id) OR (owner = u.id AND target = ?1))`;

friends.get("/players", async (c) => {
  await limit(c, "search");
  const prefix = z.string().regex(/^[a-zA-Z0-9_]{2,20}$/).parse(c.req.query("q")).toLowerCase();
  const rows = await c.env.DB.prepare(`SELECT u.id, u.name FROM users u
    WHERE ${visible} AND u.name >= ?2 AND u.name < ?3 ORDER BY u.name LIMIT 20`)
    .bind(c.var.me.id, prefix, prefix + "~").all();
  return c.json(rows.results);
});

friends.get("/friends", async (c) => {
  const id = c.var.me.id;
  const [rows, blocked] = await c.env.DB.batch<{ id: string; name: string; state: string }>([
    c.env.DB.prepare(`SELECT u.id, u.name, CASE WHEN f.accepted THEN 'friend'
        WHEN f.sender = ?1 THEN 'sent' ELSE 'received' END AS state
      FROM friendships f JOIN users u ON u.id = CASE WHEN f.sender = ?1 THEN f.target ELSE f.sender END
      WHERE f.sender = ?1 OR f.target = ?1 ORDER BY u.name`).bind(id),
    c.env.DB.prepare(`SELECT u.id, u.name FROM blocks b JOIN users u ON u.id = b.target
      WHERE b.owner = ? ORDER BY u.name`).bind(id),
  ]);
  const list = (state: string) => rows!.results.filter((r) => r.state === state).map(({ id, name }) => ({ id, name }));
  return c.json({ friends: list("friend"), sent: list("sent"), received: list("received"), blocked: blocked!.results });
});

friends.post("/friends/:id", async (c) => {
  await limit(c, "request");
  const me = c.var.me.id, other = target(c);
  const [sent] = await c.env.DB.batch([
    c.env.DB.prepare(`INSERT OR IGNORE INTO friendships (pair, sender, target)
      SELECT ?2, ?1, u.id FROM users u WHERE ${visible} AND u.id = ?3`)
      .bind(me, pair(me, other), other),
    notify(c, other, "request"),
  ]);
  if (!sent!.meta.changes) fail(409, "Request unavailable. Refresh your friends.");
  dispatch(c);
  return c.json({ ok: true });
});

friends.post("/friends/:id/accept", async (c) => {
  const me = c.var.me.id, other = target(c);
  const [accepted] = await c.env.DB.batch([
    c.env.DB.prepare("UPDATE friendships SET accepted = 1 WHERE sender = ? AND target = ? AND accepted = 0")
      .bind(other, me),
    notify(c, other, "accepted"),
  ]);
  if (!accepted!.meta.changes) fail(409, "Request no longer available.");
  dispatch(c);
  return c.json({ ok: true });
});

friends.delete("/friends/:id", async (c) => {
  await c.var.db.delete(friendships).where(eq(friendships.pair, pair(c.var.me.id, target(c))));
  return c.json({ ok: true });
});

friends.put("/blocks/:id", async (c) => {
  const owner = c.var.me.id, other = target(c);
  if (!await c.var.db.select({ id: users.id }).from(users).where(eq(users.id, other)).get()) fail(404, "No player.");
  const db = c.env.DB;
  const [live] = await db.batch<{ id: string }>([
    db.prepare(`SELECT id FROM matches WHERE mode = 'live' AND declined = 0 AND completed IS NULL
      AND ((host = ?1 AND guest = ?2) OR (host = ?2 AND guest = ?1))
      AND (hostAttempt IS NOT NULL OR guestAttempt IS NOT NULL)`).bind(owner, other),
    db.prepare("INSERT OR IGNORE INTO blocks (owner, target) VALUES (?, ?)").bind(owner, other),
    db.prepare("DELETE FROM friendships WHERE pair = ?").bind(pair(owner, other)),
    withdraw(db, owner, other),
  ]);
  for (const { id } of live!.results) {
    c.executionCtx.waitUntil(c.env.ROOMS.getByName(id).fetch("https://room/cancel", { method: "POST" }));
  }
  return c.json({ ok: true });
});

friends.delete("/blocks/:id", async (c) => {
  await c.var.db.delete(blocks).where(and(eq(blocks.owner, c.var.me.id), eq(blocks.target, target(c))));
  return c.json({ ok: true });
});

friends.post("/friend-link", async (c) => {
  const owner = c.var.me.id;
  await c.var.db.insert(links).values({ owner, token: token() }).onConflictDoNothing();
  const link = await c.var.db.select({ token: links.token }).from(links).where(eq(links.owner, owner)).get();
  if (!link) fail(409, "Create a new link.");
  return c.json(link);
});

friends.delete("/friend-link", async (c) => {
  await c.var.db.delete(links).where(eq(links.owner, c.var.me.id));
  return c.json({ ok: true });
});

friends.get("/friend-link/:token", async (c) => {
  await limit(c, "search");
  const link = z.string().regex(/^[\w-]{43}$/).parse(c.req.param("token"));
  const player = await c.env.DB.prepare(`SELECT u.id, u.name FROM users u JOIN friend_links l ON u.id = l.owner
    WHERE ${visible} AND l.token = ?2`).bind(c.var.me.id, link).first();
  if (!player) fail(404, "This friend link isn't available.");
  return c.json(player);
});

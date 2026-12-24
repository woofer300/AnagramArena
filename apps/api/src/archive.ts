import { and, asc, eq, gt } from "drizzle-orm";
import { Hono } from "hono";
import { z } from "zod";
import { archive } from "./db";
import { type ArenaEnv, fail, read } from "./http";

const itemKey = z.string().regex(/^(preferences|game-[0-9a-f]{64})$/);
const pageSize = 12;
const encode = ({ key, revision, payload }: typeof archive.$inferSelect) =>
  ({ key, revision, payload: Buffer.from(payload).toString("base64") });

export const history = new Hono<ArenaEnv>();

history.get("/", async (c) => {
  const after = z.coerce.number().int().nonnegative().parse(c.req.query("after") ?? 0);
  const rows = await c.var.db.select().from(archive)
    .where(and(eq(archive.owner, c.var.me.id), gt(archive.revision, after)))
    .orderBy(asc(archive.revision)).limit(pageSize);
  return c.json({ items: rows.map(encode), cursor: rows.at(-1)?.revision ?? after, more: rows.length === pageSize });
});

history.get("/:key", async (c) => {
  const key = itemKey.parse(c.req.param("key"));
  const row = await c.var.db.select().from(archive)
    .where(and(eq(archive.owner, c.var.me.id), eq(archive.key, key))).get();
  return c.json({ item: row ? encode(row) : null });
});

history.put("/:key", async (c) => {
  const key = itemKey.parse(c.req.param("key"));
  const { payload, revision } = await read(c, z.object({
    payload: z.base64().min(4).max(700_000), revision: z.int().nonnegative(),
  }));
  // Revision zero means insert only. Never re-create a missing item from a
  // stale nonzero revision or overwrite a concurrent bookmark edit.
  const data = Buffer.from(payload, "base64");
  const owner = c.var.me.id;
  const statement = revision === 0
    ? c.env.DB.prepare("INSERT OR IGNORE INTO archive (owner, key, payload) VALUES (?, ?, ?) RETURNING revision")
        .bind(owner, key, data)
    : c.env.DB.prepare(`UPDATE archive SET payload = ?, revision = (SELECT MAX(revision) + 1 FROM archive)
        WHERE owner = ? AND key = ? AND revision = ? RETURNING revision`).bind(data, owner, key, revision);
  const updated = await statement.first();
  if (!updated) fail(409, "History changed on another device.");
  return c.json(updated);
});

import type { RequestContext } from "./http";

// Account deletion closes all open games; a block closes just one pairing.
// Capture connected rooms in the same transaction that prevents new joins.
export async function withdraw(c: RequestContext, writes: D1PreparedStatement[], opponent: string | null = null) {
  const db = c.env.DB, owner = c.var.me.id;
  const open = `(host = ?1 OR guest = ?1) AND (?2 IS NULL OR host = ?2 OR guest = ?2)
    AND completed IS NULL AND declined = 0`;
  const [live] = await db.batch<{ id: string }>([
    db.prepare(`SELECT id FROM matches WHERE ${open} AND mode = 'live'
      AND (hostAttempt IS NOT NULL OR guestAttempt IS NOT NULL)`).bind(owner, opponent),
    ...writes,
    // Give each closure a distinct sync cursor, even on a multi-game block.
    db.prepare(`WITH closing AS MATERIALIZED (
      SELECT id, (SELECT MAX(revision) FROM matches) + ROW_NUMBER() OVER (ORDER BY id) AS next
      FROM matches WHERE ${open}
    ) UPDATE matches SET declined = 1, revision = closing.next FROM closing WHERE matches.id = closing.id`)
      .bind(owner, opponent),
  ]);
  for (const { id } of live!.results) {
    c.executionCtx.waitUntil(c.env.ROOMS.getByName(id).fetch("https://room/cancel", { method: "POST" }));
  }
}

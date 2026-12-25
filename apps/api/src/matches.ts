import { Hono } from "hono";
import { z } from "zod";
import { limit, pair } from "./friends";
import { createSchema, type Plan, reservation, type Round, roundSchema, score } from "./game";
import { type ArenaEnv, type RequestContext, fail, read } from "./http";
import { dispatch, notify } from "./push";

export const games = new Hono<ArenaEnv>();
export const nextRevision = "(SELECT MAX(revision) + 1 FROM matches)";
type Game = {
  id: string; plan: string; mode: Plan["mode"]; host: string; guest: string | null;
  accepted: number; declined: number; hostAttempt: string | null; guestAttempt: string | null;
  completed: number | null; liveStart: number | null; outcome: string | null;
};

export async function load(db: D1Database, id: string, me: string) {
  const game = await db.prepare("SELECT * FROM matches WHERE id = ? AND (host = ? OR guest = ?)")
    .bind(id, me, me).first<Game>();
  if (!game) fail(404, "Game not found.");
  return game;
}

type Row = { owner: string; performance: string; tape: number[] | null };
const decode = (row?: Row): Round | undefined => row && ({
  result: JSON.parse(row.performance), tape: row.tape ? Buffer.from(row.tape).toString("base64") : undefined,
});

export async function snapshot(db: D1Database, game: Game, me: string) {
  const host = game.host === me;
  const other = host ? game.guest : game.host;
  const opponent = other && (await db.prepare(`SELECT id, CASE WHEN EXISTS
      (SELECT 1 FROM blocks WHERE (owner = ?1 AND target = ?2) OR (owner = ?2 AND target = ?1))
      THEN 'Player unavailable' ELSE name END AS name FROM users WHERE id = ?1`).bind(other, me).first()
    ?? { id: other, name: "Deleted player" });
  // Don't even read an opponent's result before both performances are durable.
  const { results } = await db.prepare(`SELECT owner, performance, tape FROM results
    WHERE matchID = ? AND (owner = ? OR ? = 1)`).bind(game.id, me, Number(game.completed !== null)).all<Row>();
  return {
    plan: JSON.parse(game.plan) as Plan, hostID: game.host, opponent,
    invited: !host && !game.accepted, declined: Boolean(game.declined),
    attempt: host ? game.hostAttempt : game.guestAttempt, liveStart: game.liveStart,
    local: decode(results.find((r) => r.owner === me)), rival: decode(results.find((r) => r.owner === other)),
    completed: game.completed, outcome: game.outcome,
  };
}

async function current(c: RequestContext) {
  return load(c.env.DB, z.uuid().parse(c.req.param("id")), c.var.me.id);
}

games.get("/", async (c) => {
  const me = c.var.me.id;
  const after = z.coerce.number().int().nonnegative().parse(c.req.query("after") ?? 0);
  const { results } = await c.env.DB.prepare(`SELECT id, revision FROM matches
    WHERE (host = ? OR guest = ?) AND revision > ? ORDER BY revision LIMIT 50`)
    .bind(me, me, after).all<{ id: string; revision: number }>();
  return c.json({ ids: results.map((r) => r.id), cursor: results.at(-1)?.revision ?? after, more: results.length === 50 });
});

games.get("/:id", async (c) => c.json(await snapshot(c.env.DB, await current(c), c.var.me.id)));

games.post("/", async (c) => {
  await limit(c, "games");
  const { plan, opponentID, rematchID } = await read(c, createSchema);
  const db = c.env.DB, me = c.var.me.id;
  const { id, mode } = plan;
  const encoded = JSON.stringify(plan);
  if (mode === "quick" && !rematchID) {
    if (opponentID) fail(400, "Public games use matchmaking.");
    // Claim-or-create is a single transaction. The proposed plan ID also
    // identifies a retry of a successful join, which used the host's board.
    await db.batch([
      db.prepare(`UPDATE matches SET guest = ?1, joinID = ?2, accepted = 1, revision = ${nextRevision}
        WHERE id = (SELECT id FROM matches WHERE mode = 'quick' AND guest IS NULL
          AND declined = 0 AND host <> ?1 AND EXISTS (SELECT 1 FROM users WHERE id = matches.host)
          AND NOT EXISTS (SELECT 1 FROM blocks b
            WHERE (b.owner = ?1 AND b.target = matches.host) OR (b.owner = matches.host AND b.target = ?1))
          ORDER BY created, id LIMIT 1)
        AND NOT EXISTS (SELECT 1 FROM matches WHERE id = ?2 OR joinID = ?2)`).bind(me, id),
      db.prepare(`INSERT INTO notification_outbox (id, token, owner, actor, kind, matchID)
        SELECT ?, d.token, d.owner, ?, 'matched', m.id FROM matches m JOIN devices d ON d.owner = m.host
        WHERE m.joinID = ? AND changes() > 0`).bind(crypto.randomUUID(), me, id),
      db.prepare(`INSERT OR IGNORE INTO matches (id, mode, plan, host, created)
        SELECT ?1, 'quick', ?2, ?3, ?4 WHERE NOT EXISTS (SELECT 1 FROM matches WHERE joinID = ?1)`)
        .bind(id, encoded, me, Date.now()),
    ]);
    const game = await db.prepare("SELECT * FROM matches WHERE (id = ? AND host = ?) OR (joinID = ? AND guest = ?)")
      .bind(id, me, id, me).first<Game>();
    if (!game) fail(409, "Could not join the game.");
    dispatch(c);
    return c.json(await snapshot(db, game, me));
  }
  let other = opponentID;
  if (rematchID) {
    const prior = await load(db, rematchID, me);
    if (mode !== "quick" || prior.mode !== mode || !prior.completed || JSON.parse(prior.plan).key === plan.key) {
      fail(400, "Invalid rematch.");
    }
    other = (prior.host === me ? prior.guest : prior.host) ?? undefined;
  }
  if (!other || other === me) fail(400, "Choose an opponent.");
  await db.batch([
    db.prepare(`INSERT OR IGNORE INTO matches (id, mode, plan, host, guest, created)
      SELECT ?1, ?2, ?3, ?4, ?5, ?6 WHERE EXISTS (SELECT 1 FROM users WHERE id = ?5)
        AND (?2 = 'quick' OR EXISTS (SELECT 1 FROM friendships WHERE pair = ?7 AND accepted = 1))
        AND NOT EXISTS (SELECT 1 FROM blocks WHERE (owner = ?4 AND target = ?5) OR (owner = ?5 AND target = ?4))`)
      .bind(id, mode, encoded, me, other, Date.now(), pair(me, other)),
    notify(c, other, mode === "live" ? "live" : "invitation", id),
  ]);
  const game = await load(db, id, me);
  if (game.host !== me || game.guest !== other || game.plan !== encoded) fail(409, "Game already exists.");
  dispatch(c);
  return c.json(await snapshot(db, game, me));
});

for (const action of ["accept", "decline"] as const) {
  games.post(`/:id/${action}`, async (c) => {
    const game = await current(c);
    const me = c.var.me.id, db = c.env.DB;
    if (game.guest !== me && !(action === "decline" && game.mode === "live")) fail(403, "Not your invitation.");
    if (game.mode === "quick" && game.accepted) fail(409, "Already joined this match.");
    const update = action === "accept"
      ? "accepted = 1"
      : "declined = 1";
    const predicate = action === "accept" ? "accepted = 0"
      : game.mode === "live" ? "(liveStart IS NULL OR liveStart > ?)"
      : "guestAttempt IS NULL";
    const parameters = action === "decline" && game.mode === "live" ? [game.id, Date.now()] : [game.id];
    await db.batch([
      db.prepare(`UPDATE matches SET ${update}, revision = ${nextRevision}
        WHERE id = ? AND declined = 0 AND completed IS NULL AND ${predicate}`).bind(...parameters),
      notify(c, me === game.host ? game.guest! : game.host,
        action === "accept" ? "joined" : me === game.host ? "cancelled" : "declined", game.id),
    ]);
    const saved = await current(c);
    if (Boolean(saved.declined) !== (action === "decline")) fail(409, "This game already started.");
    if (saved.mode === "live" && saved.declined) {
      await c.env.ROOMS.getByName(game.id).fetch("https://room/cancel", { method: "POST" });
    }
    dispatch(c);
    return c.json(await snapshot(db, saved, me));
  });
}

games.post("/:id/start", async (c) => {
  const game = await current(c);
  const { attempt } = await read(c, reservation);
  const me = c.var.me.id, db = c.env.DB;
  const column = game.host === me ? "hostAttempt" : "guestAttempt";
  await db.prepare(`UPDATE matches SET ${column} = ?, revision = ${nextRevision}
    WHERE id = ? AND ${column} IS NULL AND declined = 0 AND (host = ? OR accepted = 1)`)
    .bind(attempt, game.id, me).run();
  const saved = await current(c);
  if (saved.declined || saved[column] !== attempt) fail(409, "This round isn't available on this device.");
  return c.json(await snapshot(db, saved, me));
});

export async function submit(db: D1Database, game: Game, me: string, attempt: string, round: Round) {
  const plan = JSON.parse(game.plan) as Plan;
  const host = game.host === me;
  if ((host ? game.hostAttempt : game.guestAttempt) !== attempt) fail(409, "Reservation does not match.");
  const total = score(plan, round);
  const performance = JSON.stringify(round.result);
  const tape = round.tape ? Buffer.from(round.tape, "base64") : null;
  // Only a newly inserted result may change the phase. Compute the outcome
  // exactly once under the same transaction as the second submission.
  await db.batch([
    db.prepare(`INSERT OR IGNORE INTO results (matchID, owner, performance, score, forfeited, tape)
      SELECT id, ?, ?, ?, ?, ? FROM matches WHERE id = ? AND declined = 0`)
      .bind(me, performance, total, Number(round.result.forfeited), tape, game.id),
    db.prepare(`UPDATE matches SET revision = ${nextRevision},
        completed = CASE WHEN (SELECT COUNT(*) FROM results r WHERE r.matchID = matches.id) = 2 THEN ? END,
        outcome = (SELECT CASE WHEN a.forfeited AND b.forfeited THEN 'void'
          WHEN a.forfeited THEN 'guest' WHEN b.forfeited THEN 'host'
          WHEN a.score = b.score THEN 'tie' WHEN a.score > b.score THEN 'host' ELSE 'guest' END
          FROM results a JOIN results b ON b.matchID = a.matchID
          WHERE a.matchID = matches.id AND a.owner = matches.host AND b.owner = matches.guest)
      WHERE id = ? AND changes() > 0 AND completed IS NULL`).bind(Date.now(), game.id),
    db.prepare(`INSERT INTO notification_outbox (id, token, owner, actor, kind, matchID)
      SELECT ?1, d.token, d.owner, ?2, CASE WHEN m.completed IS NULL THEN 'submitted' ELSE 'completed' END, m.id
      FROM matches m JOIN devices d ON d.owner = CASE WHEN m.host = ?2 THEN m.guest ELSE m.host END
      WHERE m.id = ?3 AND changes() > 0 AND m.accepted = 1 AND (m.mode != 'live' OR m.completed IS NOT NULL)`)
      .bind(crypto.randomUUID(), me, game.id),
  ]);
  const saved = await snapshot(db, await load(db, game.id, me), me);
  if (!saved.declined && JSON.stringify(saved.local?.result) !== performance) fail(409, "Result already submitted.");
  return saved;
}

games.put("/:id/result", async (c) => {
  const game = await current(c);
  if (game.mode === "live") fail(409, "Use the live room.");
  const { attempt, round } = await read(c, reservation.extend({ round: roundSchema }));
  const saved = await submit(c.env.DB, game, c.var.me.id, attempt, round);
  dispatch(c);
  return c.json(saved);
});

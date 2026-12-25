import { blob, index, integer, primaryKey, sqliteTable, text, uniqueIndex } from "drizzle-orm/sqlite-core";

export const users = sqliteTable("users", {
  id: text().primaryKey(),
  appleID: text().notNull().unique(),
  name: text().unique(),
});

export const sessions = sqliteTable("sessions", {
  digest: text().primaryKey(),
  user: text().notNull().references(() => users.id, { onDelete: "cascade" }),
  expires: integer().notNull(),
}, (s) => [index("session_owner").on(s.user), index("session_expiry").on(s.expires)]);

export const nonces = sqliteTable("nonces", {
  digest: text().primaryKey(),
  expires: integer().notNull(),
}, (n) => [index("nonce_expiry").on(n.expires)]);

// One current revision per private item. Replacing a revision moves it past
// every existing cursor, including when multiple devices sync in the same ms.
export const archive = sqliteTable("archive", {
  revision: integer().primaryKey({ autoIncrement: true }),
  owner: text().notNull().references(() => users.id, { onDelete: "cascade" }),
  key: text().notNull(),
  payload: blob({ mode: "buffer" }).notNull(),
}, (a) => [
  uniqueIndex("item_owner").on(a.owner, a.key),
  index("owner_changes").on(a.owner, a.revision),
]);

const playerID = () => text().notNull().references(() => users.id, { onDelete: "cascade" });

export const friendships = sqliteTable("friendships", {
  pair: text().primaryKey(),
  sender: playerID(),
  target: playerID(),
  accepted: integer({ mode: "boolean" }).notNull().default(false),
}, (f) => [index("sent").on(f.sender), index("received").on(f.target)]);

export const blocks = sqliteTable("blocks", {
  owner: playerID(),
  target: playerID(),
}, (b) => [primaryKey({ columns: [b.owner, b.target] }), index("blocked").on(b.target)]);

export const links = sqliteTable("friend_links", {
  owner: playerID().primaryKey(),
  token: text().notNull().unique(),
});

export const devices = sqliteTable("devices", {
  token: text().primaryKey(),
  owner: playerID(),
  session: text().notNull().references(() => sessions.digest, { onDelete: "cascade" }),
}, (d) => [index("device_owner").on(d.owner)]);

export const outbox = sqliteTable("notification_outbox", {
  id: text().notNull(),
  token: text().notNull().references(() => devices.token, { onDelete: "cascade" }),
  owner: playerID(),
  actor: playerID(),
  kind: text().notNull(),
  matchID: text(),
  attempts: integer().notNull().default(0),
  retryAt: integer().notNull().default(0),
}, (n) => [primaryKey({ columns: [n.id, n.token] }), index("due_pushes").on(n.retryAt)]);

// Exactly two seats. An unfilled public game keeps its host and board.
export const matches = sqliteTable("matches", {
  revision: integer().primaryKey({ autoIncrement: true }),
  id: text().notNull().unique(),
  mode: text({ enum: ["friend", "quick", "live"] }).notNull(),
  plan: text().notNull(),
  host: text().notNull(),
  guest: text(),
  joinID: text().unique(),
  accepted: integer({ mode: "boolean" }).notNull().default(false),
  declined: integer({ mode: "boolean" }).notNull().default(false),
  hostAttempt: text(),
  guestAttempt: text(),
  liveStart: integer(),
  created: integer().notNull(),
  completed: integer(),
  outcome: text(),
}, (m) => [
  index("host_changes").on(m.host, m.revision),
  index("guest_changes").on(m.guest, m.revision),
  index("open_matches").on(m.mode, m.guest, m.declined, m.created),
]);

export const results = sqliteTable("results", {
  matchID: text().notNull().references(() => matches.id, { onDelete: "cascade" }),
  owner: text().notNull(),
  performance: text().notNull(),
  score: integer().notNull(),
  forfeited: integer({ mode: "boolean" }).notNull(),
  tape: blob({ mode: "buffer" }),
}, (r) => [primaryKey({ columns: [r.matchID, r.owner] })]);

// Withdraw a player's open games on account deletion, or just the games
// against one opponent on a block. Each closure needs a distinct sync cursor.
export function withdraw(db: D1Database, owner: string, opponent: string | null = null) {
  return db.prepare(`WITH closing AS MATERIALIZED (
    SELECT id, (SELECT MAX(revision) FROM matches) + ROW_NUMBER() OVER (ORDER BY id) AS next
    FROM matches WHERE (host = ?1 OR guest = ?1) AND (?2 IS NULL OR host = ?2 OR guest = ?2)
      AND completed IS NULL AND declined = 0
  ) UPDATE matches SET declined = 1, revision = closing.next FROM closing WHERE matches.id = closing.id`)
    .bind(owner, opponent);
}

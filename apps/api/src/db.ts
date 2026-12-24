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

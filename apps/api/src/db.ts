import { blob, index, integer, sqliteTable, text, uniqueIndex } from "drizzle-orm/sqlite-core";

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

import { expect, test, vi } from "vitest";
import { befriend, json, player, pushes, request, worker } from "./worker";

test("search, recipient-only acceptance, deduplication and push routing", async () => {
  const a = await player("hanna"), b = await player("ha_11");
  const device = { token: "ef".repeat(32) };
  await json("/devices", b.token, "PUT", device);
  expect(await json("/players?q=HA_", a.token)).toEqual([{ id: b.id, name: b.name }]);
  expect((await request(`/friends/${a.id}`, a.token, "POST")).status).toBe(400);
  await json(`/friends/${b.id}`, a.token, "POST");
  expect((await request(`/friends/${a.id}`, b.token, "POST")).status).toBe(409);
  expect((await request(`/friends/${b.id}/accept`, a.token, "POST")).status).toBe(409);
  expect(await json("/friends", b.token)).toMatchObject({ received: [{ id: a.id }], sent: [], friends: [] });
  await json(`/friends/${a.id}/accept`, b.token, "POST");
  expect(await json("/friends", a.token)).toMatchObject({ friends: [{ id: b.id }], received: [], sent: [] });
  await vi.waitFor(() => expect(pushes).toMatchObject([{ owner: b.id, kind: "request" }]));
  await json("/auth/logout", b.token, "POST");
  const db = await worker.getD1Database("DB");
  expect(await db.prepare("SELECT * FROM devices WHERE owner = ?").bind(b.id).first()).toBeNull();
});

test("links are revocable, never auto-add, and honor blocks in both directions", async () => {
  const a = await player("laurel"), b = await player("hardy");
  const { token } = await json<{ token: string }>("/friend-link", a.token, "POST");
  const path = `/friend-link/${token}`;
  expect(await json(path, b.token)).toEqual({ id: a.id, name: a.name });
  expect(await json("/friends", a.token)).toMatchObject({ friends: [], sent: [], received: [] });
  await befriend(a, b);
  await json(`/blocks/${b.id}`, a.token, "PUT");
  expect(await json("/friends", a.token)).toMatchObject({ friends: [], blocked: [{ id: b.id }] });
  expect(await json("/players?q=la", b.token)).toEqual([]);
  expect(await json("/players?q=har", a.token)).toEqual([]);
  expect((await request(path, b.token)).status).toBe(404);
  expect((await request(`/friends/${a.id}`, b.token, "POST")).status).toBe(409);
  await json(`/blocks/${b.id}`, a.token, "DELETE");
  await json("/friend-link", a.token, "DELETE");
  expect((await request(path, b.token)).status).toBe(404);
});

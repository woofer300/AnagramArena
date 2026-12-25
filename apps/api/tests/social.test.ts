import { expect, test, vi } from "vitest";
import { board } from "./game";
import { befriend, failNextPush, json, player, pushes, request, worker } from "./worker";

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
  await vi.waitFor(() => expect(pushes.filter(p => p.owner === b.id)).toMatchObject([{ kind: "request" }]));
  await json("/auth/logout", b.token, "POST");
  const db = await worker.getD1Database("DB");
  expect(await db.prepare("SELECT * FROM devices WHERE owner = ?").bind(b.id).first()).toBeNull();
});

test.each(["unchanged", "reassigned", "blocked"])("APNs retry rechecks a device after a 503: %s", async (state) => {
  const host = await player(`from_${state}`), guest = await player(`to_${state}`);
  await befriend(host, guest);
  const device = { token: crypto.randomUUID().replaceAll("-", "") };
  await json("/devices", guest.token, "PUT", device);
  const plan = board();
  failNextPush.add(device.token);
  await json("/matches", host.token, "POST", { plan, opponentID: guest.id });
  const db = await worker.getD1Database("DB");
  const job = db.prepare("SELECT attempts, retryAt FROM notification_outbox WHERE matchID = ?").bind(plan.id);
  await vi.waitFor(async () => {
    expect(failNextPush.has(device.token)).toBe(false);
    const pending = await job.first<{ attempts: number; retryAt: number }>();
    expect(pending?.attempts).toBe(1);
    expect(pending?.retryAt).toBeGreaterThan(Date.now());
  });
  if (state === "reassigned") await json("/devices", host.token, "PUT", device);
  if (state === "blocked") await json(`/blocks/${host.id}`, guest.token, "PUT");
  await db.prepare("UPDATE notification_outbox SET retryAt = 0 WHERE matchID = ?").bind(plan.id).run();
  const trigger = new URL("/cdn-cgi/local/scheduled", await worker.ready);
  expect((await worker.dispatchFetch(trigger.href)).status).toBe(200);
  await vi.waitFor(async () => expect(await job.first()).toBeNull());
  expect(pushes.filter(p => p.matchID === plan.id)).toEqual(state === "unchanged" ? [{
    owner: guest.id, kind: "invitation", matchID: plan.id,
    aps: { alert: { title: "Anagram Arena", body: `${host.name} challenged you to a game.` }, sound: "default" },
  }] : []);
});

test("links are revocable, never auto-add, and honor blocks in both directions", async () => {
  const a = await player("laurel"), b = await player("hardy");
  const { token } = await json<{ token: string }>("/friend-link", a.token, "POST");
  const path = "/friend-link/resolve";
  expect((await request(path, undefined, "POST", { token })).status).toBe(401);
  expect((await request(path, b.token, "POST", { token: "" })).status).toBe(400);
  expect(await json(path, b.token, "POST", { token })).toEqual({ id: a.id, name: a.name });
  expect(await json("/friends", a.token)).toMatchObject({ friends: [], sent: [], received: [] });
  await befriend(a, b);
  await json(`/blocks/${b.id}`, a.token, "PUT");
  expect(await json("/friends", a.token)).toMatchObject({ friends: [], blocked: [{ id: b.id }] });
  expect(await json("/players?q=la", b.token)).toEqual([]);
  expect(await json("/players?q=har", a.token)).toEqual([]);
  expect((await request(path, b.token, "POST", { token })).status).toBe(404);
  expect((await request(`/friends/${a.id}`, b.token, "POST")).status).toBe(409);
  await json(`/blocks/${b.id}`, a.token, "DELETE");
  await json("/friend-link", a.token, "DELETE");
  expect((await request(path, b.token, "POST", { token })).status).toBe(404);
});

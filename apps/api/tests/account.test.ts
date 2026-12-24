import { expect, test } from "vitest";
import { authorization, json, player, request } from "./worker";

test("Apple signatures, audience, nonce binding, single use and session revocation", async () => {
  const credentials = await authorization("alice");
  const signIn = (body: unknown) => request("/auth/apple", undefined, "POST", body);
  expect((await signIn(await authorization("alice", "another.app"))).status).toBe(401);
  expect((await signIn({ ...credentials, nonce: crypto.randomUUID() })).status).toBe(401);
  const { token, player } = await json<{ token: string; player: { id: string } }>(
    "/auth/apple", undefined, "POST", credentials,
  );
  expect((await signIn(credentials)).status).toBe(401);
  expect((await request("/archive", token)).status).toBe(403);
  expect(await json("/me", token, "PATCH", { name: "Alice" })).toEqual({ id: player.id, name: "alice" });
  expect(await json("/auth/refresh", token, "POST")).toEqual({ id: player.id, name: "alice" });
  await json("/auth/logout", token, "POST");
  expect((await request("/me", token)).status).toBe(401);
  expect((await request("/archive")).status).toBe(401);
});

test("canonical username collisions do not merge accounts", async () => {
  const first = await player("first");
  const second = await player("second");
  expect((await request("/me", second.token, "PATCH", { name: "FIRST" })).status).toBe(409);
  expect((await request("/me", second.token, "PATCH", { name: "!" })).status).toBe(400);
  expect((await player("first")).id).toBe(first.id);
  expect(await json("/me", second.token)).toEqual({ id: second.id, name: "second" });
});

test("binary history stays private and stale saves cannot overwrite newer revisions", async () => {
  const { token } = await player("archive_user");
  const other = await player("different_user");
  const path = "/archive/preferences";
  const item = { revision: 0, payload: Buffer.from([0, 42, 255, 0]).toString("base64") };
  const { revision } = await json<{ revision: number }>(path, token, "PUT", item);
  expect(await json(path, other.token)).toEqual({ item: null });
  expect(await json("/archive", token)).toEqual({
    items: [{ ...item, key: "preferences", revision }], cursor: revision, more: false,
  });
  const update = () => request(path, token, "PUT", { ...item, revision });
  const attempts = await Promise.all([update(), update()]);
  expect(attempts.map((r) => r.status).sort()).toEqual([200, 409]);
  const page = await json<{ items: unknown[]; cursor: number }>(`/archive?after=${revision}`, token);
  expect(page.items).toHaveLength(1);
  expect(page.cursor).toBeGreaterThan(revision);
  expect(await json(`/archive?after=${page.cursor}`, token)).toEqual({ items: [], cursor: page.cursor, more: false });
});

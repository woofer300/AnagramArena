import { setTimeout as delay } from "node:timers/promises";
import { expect, test, vi } from "vitest";
import { challenge, round } from "./game";
import { authorization, json, player, request, worker } from "./worker";

function connect(path: string, token: string, attempt: string) {
  return worker.dispatchFetch(`https://arena.test/v1${path}/live`, {
    headers: { Authorization: `Bearer ${token}`, Upgrade: "websocket", "X-Arena-Attempt": attempt },
  });
}

test.each(["delete", "block"])("%s cancels a connected lobby and prevents rejoining", async (action) => {
  const { host, guest, path, plan } = await challenge(action, "live");
  const attempt = crypto.randomUUID();
  await json(path + "/start", host.token, "POST", { attempt });
  const response = await connect(path, host.token, attempt);
  expect(response.status).toBe(101);
  const socket = response.webSocket!;
  const packets: unknown[] = [];
  socket.addEventListener("message", event => packets.push(JSON.parse(String(event.data))));
  socket.accept();
  try {
    if (action === "delete") {
      await json("/me", host.token, "DELETE", { ...await authorization(host.name), code: host.name });
    } else {
      await json(`/blocks/${host.id}`, guest.token, "PUT");
    }
    await vi.waitFor(() => expect(packets).toEqual([{ id: plan.id, message: { cancel: {} } }]));
    expect((await connect(path, host.token, attempt)).status).toBe(action === "delete" ? 401 : 403);
    expect(await json(path, guest.token)).toMatchObject({ declined: true, outcome: null });
    expect((await request(path + "/accept", guest.token, "POST")).status).toBe(409);
  } finally {
    socket.close();
  }
});

test("a cancelled live lobby closes both reserved seats even if a socket never connected", async () => {
  const { host, guest, path } = await challenge("cancel", "live");
  const attempt = crypto.randomUUID();
  await json(path + "/start", host.token, "POST", { attempt });
  await json(path + "/accept", guest.token, "POST");
  await json(path + "/start", guest.token, "POST", { attempt: crypto.randomUUID() });
  await json(path + "/decline", host.token, "POST");
  expect(await json(path, guest.token)).toMatchObject({ declined: true, outcome: null });
  expect((await request(path + "/start", host.token, "POST", { attempt })).status).toBe(409);
});

test("a live room binds both seats, gates countdown, filters progress and withholds finals", async () => {
  const { host, guest, path, plan } = await challenge("live", "live");
  const a = crypto.randomUUID(), b = crypto.randomUUID();
  await json(path + "/start", host.token, "POST", { attempt: a });
  await json(path + "/accept", guest.token, "POST");
  await json(path + "/start", guest.token, "POST", { attempt: b });
  expect((await connect(path, (await player("live_other")).token, a)).status).toBe(404);
  expect((await connect(path, host.token, b)).status).toBe(403);
  expect((await request(path + "/result", host.token, "PUT", { attempt: a, round: round() })).status).toBe(409);

  async function join(token: string, attempt: string) {
    const response = await connect(path, token, attempt);
    expect(response.status).toBe(101);
    const socket = response.webSocket!;
    const messages: string[] = [];
    socket.addEventListener("message", (event) => {
      messages.push(...Object.keys(JSON.parse(String(event.data)).message));
    });
    socket.accept();
    return {
      socket, messages,
      send(message: object) { socket.send(JSON.stringify({ id: plan.id, message })); },
      wait(kind: string) { return vi.waitFor(() => expect(messages).toContain(kind)); },
    };
  }
  const left = await join(host.token, a);
  let right = await join(guest.token, b);
  try {
    left.send({ go: {} });
    left.send({ plan: { _0: plan } });
    await right.wait("plan");
    expect(right.messages).not.toContain("go");
    left.send({ ready: {} });
    right.send({ ready: {} });
    await Promise.all([right.wait("ready"), left.wait("ready")]);
    left.send({ prepare: { _0: 5 } });
    await right.wait("prepare");
    right.send({ scheduled: {} });
    await left.wait("scheduled");
    left.send({ go: {} });
    await right.wait("go");
    await delay(3050);
    const progress = { progress: { _0: { sequence: 1, count: 1, score: 100 } } };
    left.send(progress);
    left.send(progress);
    await right.wait("progress");
    expect(right.messages.filter((m) => m === "progress")).toHaveLength(1);
    right.socket.close();
    await vi.waitFor(async () => { right = await join(guest.token, b); });
    await right.wait("progress");
    expect((await request(path + "/decline", host.token, "POST")).status).toBe(409);
    left.send({ result: { _0: round(true) } });
    await left.wait("receipt");
    expect(right.messages.filter((m) => m === "progress")).toHaveLength(1);
    expect(right.messages).not.toContain("result");
    expect(await json(path, guest.token)).not.toHaveProperty("rival");
    right.send({ result: { _0: round(true) } });
    await Promise.all([left.wait("result"), right.wait("result")]);
    expect(await json(path, host.token)).toMatchObject({ outcome: "void", rival: round(true) });
  } finally {
    left.socket.close();
    right.socket.close();
  }
}, 12_000);

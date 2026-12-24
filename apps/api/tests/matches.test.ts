import { expect, test } from "vitest";
import { board, challenge, round } from "./game";
import { json, player, request } from "./worker";

test("host plays before acceptance, private results, immutable submissions and forfeit outcome", async () => {
  const { host, guest, input, path } = await challenge("early");
  const outsider = await player("outsider");
  expect((await request(path, outsider.token)).status).toBe(404);
  expect((await request("/matches", outsider.token, "POST", { ...input, plan: board() })).status).toBe(404);
  await json("/matches", host.token, "POST", input);
  const a = { attempt: crypto.randomUUID() }, b = { attempt: crypto.randomUUID() };
  expect((await request(path + "/start", guest.token, "POST", b)).status).toBe(409);
  await json(path + "/start", host.token, "POST", a);
  await json(path + "/start", host.token, "POST", a);
  expect((await request(path + "/start", host.token, "POST", b)).status).toBe(409);
  const submit = (forfeit: boolean) => request(path + "/result", host.token, "PUT", { ...a, round: round(forfeit) });
  expect((await submit(false)).status).toBe(200);
  expect((await submit(false)).status).toBe(200);
  expect((await submit(true)).status).toBe(409);
  expect(await json(path, guest.token)).not.toHaveProperty("rival");
  const accepted = await json(path + "/accept", guest.token, "POST");
  expect(accepted).toMatchObject({ invited: false, attempt: null, completed: null });
  expect(accepted).not.toHaveProperty("rival");
  await json(path + "/start", guest.token, "POST", b);
  expect((await request(path + "/decline", guest.token, "POST")).status).toBe(409);
  expect(await json(path + "/result", guest.token, "PUT", { ...b, round: round(true) }))
    .toMatchObject({ outcome: "host", local: round(true), rival: round(), completed: expect.any(Number) });
  expect(await json(path, host.token)).toMatchObject({ rival: round(true), local: round() });
});

test("decline competes with start and leaves an existing personal result intact", async () => {
  const { host, guest, path } = await challenge("decline");
  const attempt = crypto.randomUUID();
  await json(path + "/start", host.token, "POST", { attempt });
  await json(path + "/result", host.token, "PUT", { attempt, round: round() });
  await json(path + "/accept", guest.token, "POST");
  await json(path + "/decline", guest.token, "POST");
  expect((await request(path + "/start", guest.token, "POST", { attempt })).status).toBe(409);
  expect(await json(path, host.token)).toMatchObject({ declined: true, local: round(), outcome: null });
});

test("simultaneous claims and finishes do not replace a reservation or declare two forfeits a tie", async () => {
  const { host, guest, path } = await challenge("simultaneous");
  await json(path + "/accept", guest.token, "POST");
  const start = async (token: string) => {
    const responses = await Promise.all([0, 1].map(() => request(path + "/start", token, "POST", { attempt: crypto.randomUUID() })));
    expect(responses.map((r) => r.status).sort()).toEqual([200, 409]);
    return (await responses.find((r) => r.ok)!.json() as { attempt: string }).attempt;
  };
  const seats = [host, guest];
  const attempts = await Promise.all(seats.map((p) => start(p.token)));
  await Promise.all(seats.map((p, i) => json(path + "/result", p.token, "PUT", { attempt: attempts[i], round: round(true) })));
  expect(await json(path, host.token)).toMatchObject({ outcome: "void", completed: expect.any(Number) });
});

test("public find atomically joins one seat, reuses the original board and deduplicates retries", async () => {
  const host = await player("quickhost"), a = await player("quicka"), b = await player("quickb");
  const join = (token: string, plan = board("quick")) =>
    json<{ hostID: string; plan: { id: string } }>("/matches", token, "POST", { plan });
  const original = await join(host.token);
  const plan = board("quick");
  const [one, two] = await Promise.all([join(a.token, plan), join(b.token)]);
  expect([one, two].filter((r) => r.hostID === host.id).map((r) => r.plan)).toEqual([original.plan]);
  expect((await join(a.token, plan)).plan.id).toBe(one.plan.id);
  const page = await json<{ cursor: number; ids: string[] }>("/matches", host.token);
  expect(page.ids).toEqual([original.plan.id]);
  expect(await json(`/matches?after=${page.cursor}`, host.token)).toMatchObject({ ids: [] });
  expect((await request("/matches", host.token, "POST", { plan: { ...plan, homes: [0, 0, 1, 2, 3, 4, 5] } })).status).toBe(400);
});

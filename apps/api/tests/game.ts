import type { Plan, Round } from "../src/game";
import { befriend, json, player } from "./worker";

export function board(mode: Plan["mode"] = "friend"): Plan {
  return {
    id: crypto.randomUUID().toUpperCase(), mode, created: 812_345_678.125,
    config: { size: 7, seconds: 60, pool: 1000 }, key: "ACNORST",
    homes: [1, 0, 3, 2, 6, 4, 5], rank: 7, maximum: 3100,
    points: [0, 0, 0, 100, 400, 1200, 2000, 3000, 4200],
    possible: [0, 0, 0, 1, 0, 0, 0, 1, 0],
    versions: { format: 1, dictionary: 1, scoring: 1, replay: 1 },
  };
}

export function round(forfeited = false): Round {
  return {
    result: {
      start: 812_345_689.125, elapsedMS: forfeited ? 200 : 60_000,
      words: [{ word: "CAT", ms: 100, points: 100 }],
      invalid: 0, repeated: 0, taps: 3, forfeited,
    },
    tape: "AQID/wA=",
  };
}

export async function challenge(prefix: string, mode: Plan["mode"] = "friend") {
  const host = await player(`${prefix}_a`), guest = await player(`${prefix}_b`);
  await befriend(host, guest);
  const plan = board(mode), path = `/matches/${plan.id}`;
  const input = { plan, opponentID: guest.id };
  await json("/matches", host.token, "POST", input);
  return { path, plan, input, host, guest };
}

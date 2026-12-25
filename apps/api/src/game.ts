import { z } from "zod";
import { fail } from "./http";

// Field names match the native Codable types. Swift dates are seconds since
// 2001-01-01; server timestamps and API cursors are integers.
const points = [0, 0, 0, 100, 400, 1200, 2000, 3000, 4200];
const date = z.number().min(-63114076800).max(63113904000);
const count = z.int().min(0).max(100_000_000);
const uuid = z.uuid();

export const planSchema = z.object({
  id: uuid, mode: z.enum(["friend", "quick", "live"]), created: date,
  config: z.object({
    size: z.union([z.literal(6), z.literal(7)]),
    seconds: z.int().positive().max(Math.floor(Number.MAX_SAFE_INTEGER / 1000)),
    pool: z.literal([0, 50, 250, 1000, 5000]),
  }),
  key: z.string().regex(/^[A-Z]{6,7}$/),
  homes: z.array(z.int().min(0).max(6)).min(6).max(7),
  rank: z.int().positive().max(27_555),
  maximum: z.int().positive().max(290_700),
  possible: z.array(z.int().min(0).max(1000)).length(9),
  points: z.array(z.int()).length(9),
  versions: z.object({ format: z.literal(1), dictionary: z.literal(1), scoring: z.literal(1), replay: z.literal(1) }),
}).refine(({ key, homes, config, rank, maximum, possible, points: table, mode }) =>
  key.length === config.size && [...key].sort().join("") === key &&
  [...homes].sort().join("") === "0123456".slice(0, config.size) &&
  (!config.pool || config.pool >= rank) && table.every((p, i) => points[i] === p) &&
  possible[config.size]! > 0 && possible.every((n, i) => (i >= 3 && i <= config.size) || n === 0) &&
  possible.reduce((sum, n, i) => sum + n * points[i]!, 0) === maximum &&
  (mode !== "quick" || (config.size === 7 && config.seconds === 60 && config.pool === 1000)));

export const createSchema = z.object({ plan: planSchema, opponentID: uuid.optional(), rematchID: uuid.optional() });
export const reservation = z.object({ attempt: uuid });
export const roundSchema = z.object({
  result: z.object({
    start: date, elapsedMS: z.int().nonnegative(),
    words: z.array(z.object({ word: z.string().regex(/^[A-Z]{3,7}$/), ms: z.int().nonnegative(), points: count })).max(1000),
    invalid: count, repeated: count, taps: count, forfeited: z.boolean(),
  }),
  // A bad optional recording must not reject a valid performance.
  tape: z.base64().refine((data) => Buffer.byteLength(data, "base64") <= 128 * 1024).optional().catch(undefined),
});
export type Plan = z.infer<typeof planSchema>;
export type Round = z.infer<typeof roundSchema>;

// Basic consistency, not a second dictionary or a server-side game engine.
export function score(plan: Plan, { result }: Round) {
  const limit = plan.config.seconds * 1000;
  if (result.elapsedMS > limit || (!result.forfeited && result.elapsedMS !== limit)) fail(400, "Invalid duration.");
  const remaining = [...plan.possible];
  const found = new Set<string>();
  let previous = 0, total = 0;
  for (const hit of result.words) {
    const letters = [...plan.key];
    const n = hit.word.length;
    if (found.has(hit.word) || hit.ms < previous || hit.ms > result.elapsedMS ||
        hit.points !== points[n] || !remaining[n]) fail(400, "Invalid result.");
    for (const letter of hit.word) {
      const i = letters.indexOf(letter);
      if (i < 0) fail(400, "Invalid letters.");
      letters.splice(i, 1);
    }
    remaining[n]!--;
    found.add(hit.word);
    total += hit.points;
    previous = hit.ms;
  }
  return total;
}

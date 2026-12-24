import { drizzle } from "drizzle-orm/d1";
import { Hono } from "hono";
import { bodyLimit } from "hono/body-limit";
import { HTTPException } from "hono/http-exception";
import { ZodError } from "zod";
import { history } from "./archive";
import { auth } from "./auth";
import { friends } from "./friends";
import type { ArenaEnv, Bindings } from "./http";
import { upgrade } from "./live";
import { games } from "./matches";
import { deliver, registrations } from "./push";

export { LiveRoom } from "./live";

const app = new Hono<ArenaEnv>().basePath("/v1");
app.onError((error, c) => {
  if (error instanceof HTTPException) return c.json({ error: error.message }, error.status);
  if (error instanceof ZodError) return c.json({ error: "Invalid request." }, 400);
  console.error("Request failed", c.req.method, c.req.routePath, error.name);
  return c.json({ error: "Could not complete this request." }, 500);
});
app.use("*", bodyLimit({ maxSize: 768 * 1024, onError: (c) => c.json({ error: "Request too large." }, 413) }));
app.use("*", async (c, next) => {
  c.header("Cache-Control", "private, no-store");
  c.set("db", drizzle(c.env.DB));
  await next();
});
app.get("/health", (c) => c.json({ ok: true }));
app.route("/", auth);
app.use("*", async (c, next) => {
  if (!c.var.me.name) return c.json({ error: "Choose a username first." }, 403);
  await next();
});
app.route("/archive", history);
app.route("/", friends);
app.route("/devices", registrations);
app.get("/matches/:id/live", upgrade);
app.route("/matches", games);

export default {
  fetch: app.fetch,
  scheduled: (_event: ScheduledController, env: Bindings, ctx: ExecutionContext) => ctx.waitUntil(deliver(env)),
};

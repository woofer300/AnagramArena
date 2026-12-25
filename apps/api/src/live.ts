import { DurableObject } from "cloudflare:workers";
import { z } from "zod";
import { type Plan, planSchema, roundSchema } from "./game";
import { type Bindings, fail, type RequestContext } from "./http";
import { load, nextRevision, submit } from "./matches";
import { deliver } from "./push";

export async function upgrade(c: RequestContext) {
  if (c.req.header("Upgrade")?.toLowerCase() !== "websocket") fail(400, "Expected WebSocket.");
  const id = z.uuid().parse(c.req.param("id"));
  const attempt = z.uuid().parse(c.req.header("X-Arena-Attempt"));
  const me = c.var.me.id;
  const game = await load(c.env.DB, id, me);
  if (game.mode !== "live" || game.declined || game.completed ||
      (game.host === me ? game.hostAttempt : game.guestAttempt) !== attempt) {
    fail(403, "This live seat isn't available.");
  }
  // Build fresh headers. The caller cannot choose a seat or forward a bearer
  // token to the room, and no credential appears in a URL.
  return c.env.ROOMS.getByName(id).fetch(`https://room/${id}`, {
    headers: { Upgrade: "websocket", "X-Player": me, "X-Attempt": attempt },
  });
}

type Seat = {
  id: string; owner: string; attempt: string; host: boolean; ready: boolean;
  prepared: boolean; scheduled: boolean; plan: Plan; start?: number;
  progress?: { sequence: number; score: number; count: number };
};

const empty = z.strictObject({});
const stamp = z.number().min(0).max(86_400);
// Swift's synthesized Codable enum encodes unnamed associated values as _0, _1.
const packet = z.object({
  id: z.uuid(),
  message: z.union([
    z.strictObject({ plan: z.object({ _0: planSchema }) }),
    z.strictObject({ loaded: empty }), z.strictObject({ ready: empty }), z.strictObject({ cancel: empty }),
    z.strictObject({ probe: z.object({ _0: stamp }) }), z.strictObject({ echo: z.object({ _0: stamp, _1: stamp }) }),
    z.strictObject({ prepare: z.object({ _0: stamp }) }), z.strictObject({ scheduled: empty }),
    z.strictObject({ go: empty }),
    z.strictObject({ progress: z.object({ _0: z.object({
      sequence: z.int().positive(), score: z.int().nonnegative(), count: z.int().nonnegative(),
    }) }) }),
    z.strictObject({ result: z.object({ _0: roundSchema }) }), z.strictObject({ receipt: empty }),
  ]),
});

function seat(ws: WebSocket): Seat {
  return ws.deserializeAttachment();
}

export class LiveRoom extends DurableObject<Bindings> {
  async fetch(request: Request) {
    if (request.method === "POST") {
      this.closeRoom();
      return new Response(null);
    }
    const id = new URL(request.url).pathname.slice(1), owner = request.headers.get("X-Player")!;
    const game = await load(this.env.DB, id, owner);
    const host = game.host === owner;
    const grace = await this.ctx.storage.get<number>("reconnect:" + owner);
    if (game.declined || game.completed || (game.liveStart && (!grace || Date.now() >= grace))) {
      return new Response(null, { status: 409 });
    }
    if (this.ctx.getWebSockets(owner).length) return new Response(null, { status: 409 });
    const [client, server] = Object.values(new WebSocketPair()) as [WebSocket, WebSocket];
    this.ctx.acceptWebSocket(server, [owner]);
    const state: Seat = {
      id, owner, host, attempt: request.headers.get("X-Attempt")!, plan: JSON.parse(game.plan),
      ready: !!game.liveStart, prepared: false, scheduled: false, start: game.liveStart ?? undefined,
    };
    server.serializeAttachment(state);
    if (grace) {
      await this.ctx.storage.delete("reconnect:" + owner);
      // The peer may not score again before time runs out. Replay only their
      // last cumulative progress, never a result or any part of their tape.
      const peer = this.ctx.getWebSockets().find((socket) => seat(socket).owner !== owner);
      const progress = peer && seat(peer).progress;
      if (progress) server.send(JSON.stringify({ id, message: { progress: { _0: progress } } }));
    }
    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, data: string | ArrayBuffer) {
    const bytes = typeof data === "string" ? new TextEncoder().encode(data) : new Uint8Array(data);
    if (bytes.byteLength > 64_000) return ws.close(1009, "Packet too large");
    const local = seat(ws);
    let value: unknown;
    try { value = JSON.parse(new TextDecoder().decode(bytes)); }
    catch { return ws.close(1008, "Invalid JSON"); }
    const decoded = packet.safeParse(value);
    if (!decoded.success || decoded.data.id !== local.id) return ws.close(1008, "Invalid packet");
    const peer = this.ctx.getWebSockets().find((socket) => seat(socket).owner !== local.owner);
    const remote = peer && seat(peer);
    const message = decoded.data.message;
    const now = Date.now();
    if (local.start && now >= local.start + local.plan.config.seconds * 1000 + 14_000) return this.closeRoom();
    if ("cancel" in message && (!local.start || now < local.start)) {
      return this.cancel(local.id);
    }
    if ("result" in message) {
      if (!local.start || now < local.start || message.result._0.result.elapsedMS > now - local.start + 1000) return;
      const game = await load(this.env.DB, local.id, local.owner);
      const saved = await submit(this.env.DB, game, local.owner, local.attempt, message.result._0);
      if (!saved.local) return this.closeRoom();
      // Acknowledge the durable write, not merely the arrival of a packet.
      // Never relay a raw final to a player who hasn't submitted yet.
      ws.send(JSON.stringify({ id: local.id, message: { receipt: {} } }));
      if (saved.rival) {
        ws.send(JSON.stringify({ id: local.id, message: { result: { _0: saved.rival } } }));
        peer?.send(JSON.stringify({ id: local.id, message: { result: { _0: saved.local } } }));
        this.ctx.waitUntil(deliver(this.env));
      }
      return;
    }
    if ("progress" in message) {
      const p = message.progress._0;
      if (!local.start || now < local.start || bytes.length > 1000 || p.sequence <= (local.progress?.sequence ?? 0) ||
          p.score <= (local.progress?.score ?? 0) || p.count <= (local.progress?.count ?? 0) ||
          p.score > local.plan.maximum || p.count > local.plan.possible.reduce((a, b) => a + b, 0)) return;
      local.progress = p;
      ws.serializeAttachment(local);
      peer?.send(JSON.stringify(decoded.data));
      return;
    }
    if (!peer || !remote || local.start || "receipt" in message) {
      return;
    } else if ("plan" in message) {
      if (!local.host || JSON.stringify(local.plan) !== JSON.stringify(message.plan._0)) return;
    } else if ("loaded" in message) {
      if (local.host) return;
    } else if ("ready" in message) {
      local.ready = true;
    } else {
      if (!local.ready || !remote.ready) return;
      if (local.host !== ("probe" in message || "prepare" in message || "go" in message)) return;
      if ("prepare" in message) local.prepared = true;
      if ("scheduled" in message && remote.prepared) local.scheduled = true;
      if ("go" in message) {
        if (!local.prepared || !remote.scheduled) return;
        // Clients negotiate the precise monotonic start. Bound server-side
        // delivery using the start of the three-second countdown.
        const start = now + 3000;
        const result = await this.env.DB.prepare(`UPDATE matches SET liveStart = ?, revision = ${nextRevision}
          WHERE id = ? AND liveStart IS NULL AND declined = 0 AND accepted = 1`).bind(start, local.id).run();
        if (!result.meta.changes) return this.closeRoom();
        local.start = remote.start = start;
        peer.serializeAttachment(remote);
      }
    }
    ws.serializeAttachment(local);
    peer.send(JSON.stringify(decoded.data));
  }

  async webSocketClose(ws: WebSocket) {
    const local = seat(ws);
    if (!local.start || Date.now() < local.start) return this.cancel(local.id);
    const deadline = Date.now() + 8000;
    await this.ctx.storage.put("reconnect:" + local.owner, deadline);
    const alarm = await this.ctx.storage.getAlarm();
    if (!alarm || alarm > deadline) await this.ctx.storage.setAlarm(deadline);
  }

  async webSocketError(ws: WebSocket) { await this.webSocketClose(ws); }

  async alarm() {
    const deadlines = await this.ctx.storage.list<number>({ prefix: "reconnect:" });
    const first = Math.min(...deadlines.values());
    if (first <= Date.now()) {
      this.closeRoom();
      await this.ctx.storage.delete([...deadlines.keys()]);
    } else if (deadlines.size) await this.ctx.storage.setAlarm(first);
  }

  private async cancel(id: string) {
    await this.env.DB.prepare(`UPDATE matches SET declined = 1, revision = ${nextRevision}
      WHERE id = ? AND declined = 0 AND (liveStart IS NULL OR liveStart > ?)`).bind(id, Date.now()).run();
    this.closeRoom();
  }

  private closeRoom() {
    for (const socket of this.ctx.getWebSockets()) {
      if (socket.readyState !== WebSocket.OPEN) continue;
      const { id, start } = seat(socket);
      // End a waiting lobby immediately, without waiting for the transport's
      // close handshake. A running round keeps its original local deadline.
      if (!start || Date.now() < start) socket.send(JSON.stringify({ id, message: { cancel: {} } }));
      socket.close(1000, "Room closed");
    }
  }
}

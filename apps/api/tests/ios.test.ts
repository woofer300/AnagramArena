import { execFile } from "node:child_process";
import { resolve } from "node:path";
import { promisify } from "node:util";
import { expect, test } from "vitest";
import { authorization, worker } from "./worker";

// Opt in on a Mac. Run the actual Swift networking code against this test's
// ephemeral D1 and WebSocket rooms, not a second implementation of the wire.
const simulator = process.env.ARENA_IOS_SIMULATOR;
test.runIf(simulator)("native account, history, async and live clients interoperate", async () => {
  const root = new URL("/v1", await worker.ready);
  expect(root.hostname).toBe("127.0.0.1");
  const { stdout } = await promisify(execFile)("xcodebuild", [
    "test", "-project", resolve("../ios/AnagramArena.xcodeproj"), "-scheme", "AnagramArena",
    "-destination", `platform=iOS Simulator,id=${simulator}`, "-parallel-testing-enabled", "NO",
    "-only-testing:AnagramArenaTests/WorkerTests", "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) ARENA_INTEGRATION",
  ], {
    env: {
      ...process.env,
      TEST_RUNNER_ARENA_WORKER_URL: root.href,
      TEST_RUNNER_ARENA_HOST: JSON.stringify(await authorization("native_host")),
      TEST_RUNNER_ARENA_GUEST: JSON.stringify(await authorization("native_guest")),
    },
    maxBuffer: 16 * 1024 * 1024,
  });
  expect(stdout).toContain("Suite WorkerTests passed");
}, 180_000);

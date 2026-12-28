"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { buildNotificationWithRetry } = require("../src/notificationRetry");

test("notification creation retries a transient builder failure with bounded backoff", async () => {
  let calls = 0;
  const delays = [];
  const payload = { id: "event-1", type: "group_message" };
  const result = await buildNotificationWithRetry({
    async build(value) {
      assert.equal(value, payload);
      calls++;
      if (calls < 3) throw new Error("temporary Firestore failure");
      return { created: 1, grouped: 0, skipped: 0 };
    },
  }, payload, {
    attempts: 3,
    baseDelayMs: 10,
    sleep: async (ms) => { delays.push(ms); },
    logger: { error() {} },
  });
  assert.equal(calls, 3);
  assert.deepEqual(delays, [10, 20]);
  assert.deepEqual(result, { created: 1, grouped: 0, skipped: 0 });
});

test("notification creation stops after the configured retry bound", async () => {
  let calls = 0;
  let logged = 0;
  const failure = new Error("Firestore unavailable");
  await assert.rejects(() => buildNotificationWithRetry({
    async build() {
      calls++;
      throw failure;
    },
  }, { id: "event-2", type: "friend_request" }, {
    attempts: 2,
    sleep: async () => {},
    logger: { error() { logged++; } },
  }), (error) => error === failure);
  assert.equal(calls, 2);
  assert.equal(logged, 1);
});

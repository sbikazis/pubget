"use strict";

// Notification creation is safe to retry because the builder uses stable
// event IDs and transactional idempotency receipts. Retry only the builder
// operation; never replay the domain mutation that produced the event.
async function buildNotificationWithRetry(
  notificationBuilder,
  payload,
  { attempts = 3, baseDelayMs = 100, sleep = (ms) =>
    new Promise((resolve) => setTimeout(resolve, ms)), logger = console } = {},
) {
  if (!notificationBuilder || typeof notificationBuilder.build !== "function") {
    return { created: 0, grouped: 0, skipped: 0 };
  }
  const maxAttempts = Math.max(1, Math.min(5, Number(attempts) || 3));
  let lastError;
  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    try {
      return await notificationBuilder.build(payload);
    } catch (error) {
      lastError = error;
      if (attempt === maxAttempts) break;
      const delay = Math.min(2000, Math.max(0, baseDelayMs) * (2 ** (attempt - 1)));
      await sleep(delay);
    }
  }
  logger.error?.("Notification creation exhausted safe retries", {
    notificationId: payload && payload.id,
    type: payload && payload.type,
    attempts: maxAttempts,
    error: lastError,
  });
  throw lastError;
}

module.exports = { buildNotificationWithRetry };

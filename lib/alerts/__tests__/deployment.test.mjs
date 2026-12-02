import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile, access } from "node:fs/promises";

const root = new URL("../../../", import.meta.url);
test("all default Vercel cron jobs run no more than once daily on Hobby", async () => {
  const config = JSON.parse(await readFile(new URL("vercel.json", root), "utf8"));
  assert.equal(config.crons.find((job) => job.path === "/api/cron/evaluate-alerts")?.schedule, "0 3 * * *");
  assert.equal(config.crons.find((job) => job.path === "/api/cron/curate-factors")?.schedule, "0 2 * * *");
  for (const job of config.crons) {
    const fields = job.schedule.trim().split(/\s+/);
    assert.equal(fields.length, 5);
    assert.match(fields[0], /^(?:[0-9]|[1-5][0-9])$/);
    assert.match(fields[1], /^(?:[0-9]|1[0-9]|2[0-3])$/);
    assert.deepEqual(fields.slice(2), ["*", "*", "*"]);
    await access(new URL(`app${job.path}/route.ts`, root));
  }
});

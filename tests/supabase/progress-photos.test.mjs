import assert from "node:assert/strict";
import { test } from "node:test";
import { attachProgressPhotos, handleProgressPhoto } from "../../supabase/functions/_shared/progress_photos.ts";

test("a missing upload waits only between storage checks", async (t) => {
  const events = [];
  t.mock.method(globalThis, "setTimeout", (resolve, ms) => {
    events.push(ms);
    resolve();
  });
  const storage = {
    async exists() { events.push("check"); return { data: false }; },
    async list() { return { data: [] }; },
  };
  const admin = { storage: { from: () => storage } };
  const user = "11111111-1111-4111-8111-111111111111";
  const path = `${user}/2026/12/22222222-2222-4222-8222-222222222222.jpg`;

  const result = await handleProgressPhoto(admin, "progress_photo_save", { path }, "", user);
  assert.deepEqual(result, { ok: false, error: "upload_missing", field: "path" });
  assert.deepEqual(events, ["check", 250, "check", 250, "check"]);
});

test("partial signing results stay with the matching photo", async () => {
  const photos = ["a.jpg", "b.jpg", "c.jpg"].map(path => ({ storage_path: path }));
  const storage = {
    async createSignedUrls(paths) {
      assert.deepEqual(paths, ["a.jpg", "b.jpg", "c.jpg"]);
      return { data: [
        { path: "c.jpg", signedUrl: "url-c" },
        { path: "a.jpg", signedUrl: "url-a" },
      ] };
    },
  };
  const admin = {
    rpc: async () => ({ data: photos }),
    storage: { from: () => storage },
  };

  const dashboard = {};
  await attachProgressPhotos(admin, dashboard, null);
  assert.deepEqual(dashboard.progress_photos.map(photo => photo.url), ["url-a", null, "url-c"]);
});

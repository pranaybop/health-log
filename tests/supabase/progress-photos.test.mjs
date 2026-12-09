import assert from "node:assert/strict";
import { test } from "node:test";
import { attachProgressPhotos } from "../../supabase/functions/_shared/progress_photos.ts";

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

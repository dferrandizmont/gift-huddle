import { expect, test } from "vitest";
import worker from "../../app/deploy/web/font-cache";

const family = "https://web.gifthuddle.app/fallback-fonts/notosans";

function assets(response: Response): { ASSETS: Fetcher } {
  return {
    ASSETS: {
      fetch: async () => response,
      connect: () => { throw new Error("unexpected socket"); },
    },
  };
}

test("a navigation to a missing versioned font revalidates the SPA fallback", async () => {
  const response = await worker.fetch(new Request(`${family}/v1/absent.woff2`, {
    headers: { "Sec-Fetch-Mode": "navigate" },
  }), assets(new Response("<!doctype html>", {
    headers: { "Content-Type": "text/html; charset=utf-8", ETag: '"index"' },
  })));
  expect(response.headers.get("Cache-Control")).toBe("no-cache");
  expect(response.headers.get("ETag")).toBe('"index"');
  expect(await response.text()).toBe("<!doctype html>");
});

test.each([
  ["v37/font.9.woff2", 200, "public, max-age=31536000, immutable"],
  ["variable.woff2", 200, "no-cache"],
  ["v37/absent.woff2", 404, "no-cache"],
] as const)("sets cache policy for %s with status %d", async (path, status, cache) => {
  const response = await worker.fetch(new Request(`${family}/${path}`, {
    method: "HEAD",
  }), assets(new Response(null, {
    status,
    headers: { "Content-Type": "font/woff2", "Cache-Control": "no-cache", ETag: '"font"' },
  })));
  expect(response.status).toBe(status);
  expect(response.headers.get("Cache-Control")).toBe(cache);
  expect(response.headers.get("ETag")).toBe('"font"');
});

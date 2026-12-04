export default {
  async fetch(request: Request, env: { ASSETS: Fetcher }): Promise<Response> {
    const asset = await env.ASSETS.fetch(request);
    const pathname = new URL(request.url).pathname;
    const contentType = asset.headers.get("Content-Type")?.split(";")[0]?.trim();
    const versionedFont =
      asset.ok &&
      contentType === "font/woff2" &&
      /^\/fallback-fonts\/[a-z0-9-]+\/v[0-9]+\/[\w.-]+\.woff2$/.test(pathname);
    if (!versionedFont && contentType !== "text/html") return asset;

    const response = new Response(asset.body, asset);
    response.headers.set(
      "Cache-Control",
      versionedFont ? "public, max-age=31536000, immutable" : "no-cache",
    );
    return response;
  },
};

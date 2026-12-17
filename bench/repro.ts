import { createConnection } from "node:net";

const connection = process.env.BUN50918_CONNECTION ?? "keep-alive";
if (!["keep-alive", "close"].includes(connection)) throw Error("Expected keep-alive or close");

const reporterHeaders = process.env.BUN50918_REPORTER_HEADERS === "1";
const server = Bun.serve({
  hostname: "127.0.0.1",
  port: 0,
  async fetch(req) {
    const path = new URL(req.url).pathname;
    if (path.startsWith("/deferred")) await Bun.sleep(1);
    return new Response("x".repeat(path.endsWith("/small") ? 2_000 : 20_000), {
      headers: reporterHeaders ? { "Content-Type": "text/plain" } : { "Content-Type": "text/plain", "X-Bun-Probe": path },
    });
  },
});

async function check(path: string) {
  const socket = createConnection({ host: "127.0.0.1", port: server.port! });
  try {
    await new Promise<void>((ok, fail) => {
      socket.once("error", fail);
      socket.once("connect", ok);
      socket.setTimeout(10_000, () => socket.destroy(new Error("local probe timed out")));
    });
    // The listener and client endpoints are known before either side sends its first byte.
    const peer = socket.localPort!;
    const listener = server.port!;
    process.stderr.write(`B50918_CASE ${listener} ${peer} ${path}\n`);
    const closeHeader = connection === "close" ? "Connection: close\r\n" : "";
    // The default mirrors Bun.fetch's HTTP/1.1 request without relying on its client send calls.
    socket.write(
      `GET ${path} HTTP/1.1\r\nHost: 127.0.0.1:${listener}\r\nUser-Agent: Bun/${Bun.version}\r\nAccept: */*\r\nAccept-Encoding: gzip, deflate, br, zstd\r\n${closeHeader}\r\n`,
    );
    const length = path.endsWith("/small") ? 2_000 : 20_000;
    let raw: Buffer = Buffer.alloc(0);
    for await (const chunk of socket) {
      raw = Buffer.concat([raw, chunk as Buffer]);
      const headerEnd = raw.indexOf("\r\n\r\n");
      if (headerEnd >= 0 && raw.length >= headerEnd + 4 + length) break;
    }
    const split = raw.indexOf("\r\n\r\n");
    if (split < 0) throw Error("Incomplete HTTP headers");
    const [status, ...lines] = raw.toString("latin1", 0, split).split("\r\n");
    const header = (name: string) =>
      lines.find((line) => line.toLowerCase().startsWith(name + ":"))?.slice(name.length + 1).trim();
    if (
      !status.startsWith("HTTP/1.1 200 ") ||
      header("content-type") !== "text/plain" ||
      header("x-bun-probe") !== (reporterHeaders ? undefined : path) ||
      header("content-length") !== String(length) ||
      !raw.subarray(split + 4).equals(Buffer.alloc(length, 0x78))
    ) throw Error("Incorrect HTTP response for " + path);
    process.stderr.write(`B50918_WIRE ${listener} ${peer} ${raw.length}\n`);
  } finally {
    socket.destroy();
  }
}

try {
  for (const path of ["/sync/large", "/deferred/large", "/deferred/small"]) await check(path);
} finally {
  await server.stop(true);
}

// Validate SysML v2 files with the sysml-v2-lsp language server.
//
// Starts the server over stdio, opens every .sysml/.kerml file under the given
// directories, waits for diagnostics to settle and prints one line per issue:
//   SEVERITY <tab> file <tab> line <tab> column <tab> source <tab> message
// A summary goes to stderr. Exits 1 when there are errors.
//
// usage: node lsp_check.mjs [--settle ms] [--min-severity error|warning|info|hint] <dir-or-file>...
import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const SERVER = process.env.SYSML_LSP ??
  path.join(path.dirname(fileURLToPath(import.meta.url)), "node_modules", "sysml-v2-lsp", "dist", "server", "server.js");

const args = process.argv.slice(2);
let settle = 2000, minSeverity = 4;
const roots = [];
for (let i = 0; i < args.length; i++) {
  if (args[i] === "--settle") settle = Number(args[++i]);
  else if (args[i] === "--min-severity") minSeverity = { error: 1, warning: 2, info: 3, hint: 4 }[args[++i]];
  else roots.push(path.resolve(args[i]));
}
if (!roots.length) { console.error("usage: node lsp_check.mjs [--settle ms] <dir-or-file>..."); process.exit(2); }

const files = [];
const walk = (p) => {
  const st = fs.statSync(p);
  if (st.isFile()) { if (/\.(sysml|kerml)$/.test(p)) files.push(p); return; }
  for (const e of fs.readdirSync(p, { withFileTypes: true }))
    if (!["node_modules", ".git"].includes(e.name)) walk(path.join(p, e.name));
};
roots.forEach(walk);

const srv = spawn(process.execPath, [SERVER, "--stdio"], { stdio: ["pipe", "pipe", "pipe"] });
srv.stderr.on("data", () => {});
let id = 0, buf = Buffer.alloc(0), lastDiag = Date.now();
const diags = new Map(), pending = new Map();
const send = (msg) => {
  const s = JSON.stringify({ jsonrpc: "2.0", ...msg });
  srv.stdin.write(`Content-Length: ${Buffer.byteLength(s)}\r\n\r\n${s}`);
};
const request = (method, params) => new Promise(r => { const i = ++id; pending.set(i, r); send({ id: i, method, params }); });
srv.stdout.on("data", chunk => {
  buf = Buffer.concat([buf, chunk]);
  for (;;) {
    const h = buf.indexOf("\r\n\r\n"); if (h < 0) return;
    const len = Number(/Content-Length: (\d+)/i.exec(buf.slice(0, h).toString())[1]);
    if (buf.length < h + 4 + len) return;
    const msg = JSON.parse(buf.slice(h + 4, h + 4 + len).toString()); buf = buf.slice(h + 4 + len);
    if (msg.id !== undefined && pending.has(msg.id)) { pending.get(msg.id)(msg.result); pending.delete(msg.id); }
    else if (msg.method === "textDocument/publishDiagnostics") { diags.set(msg.params.uri, msg.params.diagnostics); lastDiag = Date.now(); }
    else if (msg.id !== undefined && msg.method)
      send({ id: msg.id, result: msg.method === "workspace/configuration" ? msg.params.items.map(() => ({})) : null });
  }
});

const rootUri = pathToFileURL(roots[0]).href;
await request("initialize", {
  processId: process.pid, rootUri, workspaceFolders: roots.map(r => ({ uri: pathToFileURL(r).href, name: path.basename(r) })),
  capabilities: { workspace: { configuration: true, workspaceFolders: true }, textDocument: { publishDiagnostics: {} } }
});
send({ method: "initialized", params: {} });
for (const f of files)
  send({ method: "textDocument/didOpen", params: { textDocument: { uri: pathToFileURL(f).href, languageId: "sysml", version: 1, text: fs.readFileSync(f, "utf8") } } });

// Wait until every file has diagnostics and nothing new arrived for `settle` ms.
const start = Date.now();
while (Date.now() - start < 600000) {
  await new Promise(r => setTimeout(r, 250));
  if (diags.size >= files.length && Date.now() - lastDiag > settle) break;
}

const sev = { 1: "ERROR", 2: "WARNING", 3: "INFO", 4: "HINT" };
const counts = {};
for (const [uri, ds] of [...diags].sort())
  for (const d of ds) {
    if (d.severity > minSeverity) continue;
    const s = sev[d.severity] ?? d.severity;
    counts[s] = (counts[s] ?? 0) + 1;
    console.log([s, path.relative(process.cwd(), decodeURIComponent(new URL(uri).pathname)), d.range.start.line + 1,
      d.range.start.character + 1, d.code ?? d.source ?? "", d.message.replace(/\n/g, " ")].join("\t"));
  }
console.error(`${files.length} files: ` + (Object.entries(counts).map(([k, v]) => `${v} ${k.toLowerCase()}`).join(", ") || "no issues"));
srv.kill();
process.exit(counts.ERROR ? 1 : 0);

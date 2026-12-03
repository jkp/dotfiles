// Write config.toml the way Codex itself does (/hooks trust, settings): `codex app-server`'s
// config/batchWrite RPC, which edits the file in place with toml_edit.
//   CODEX_HOME=<dir> node codex-config-write.mjs '<edits JSON array>'
import { spawn } from "node:child_process";
const p = spawn("codex", ["app-server"], { stdio: ["pipe", "pipe", "inherit"] });
let buf = "";
const send = (o) => p.stdin.write(JSON.stringify(o) + "\n");
const done = (code, out) => { out && console.error(out); p.kill(); process.exit(code); };
p.stdout.on("data", (d) => {
  buf += d;
  for (let i; (i = buf.indexOf("\n")) >= 0; ) {
    const m = JSON.parse(buf.slice(0, i));
    buf = buf.slice(i + 1);
    if (m.id === 1) {
      send({ method: "initialized" });
      send({ id: 2, method: "config/batchWrite", params: { edits: JSON.parse(process.argv[2]) } });
    }
    if (m.id === 2) done(m.result?.status === "ok" ? 0 : 1, m.result?.status === "ok" ? "" : JSON.stringify(m));
  }
});
send({ id: 1, method: "initialize", params: { clientInfo: { name: "dotfiles-tests", version: "0" } } });
setTimeout(() => done(1, "codex config/batchWrite timed out"), 20000);

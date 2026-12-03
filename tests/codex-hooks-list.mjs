// Print the hooks Codex sees for a cwd, with each one's trust status, via `codex app-server`'s
// hooks/list RPC (what /hooks reads). From jkp's coord-hooks-spike test/codex-hooks-list.mjs.
//   CODEX_HOME=<dir> node codex-hooks-list.mjs <cwd>
import { spawn } from "node:child_process";
const p = spawn("codex", ["app-server"], { stdio: ["pipe", "pipe", "inherit"] });
let buf = "";
const send = (o) => p.stdin.write(JSON.stringify(o) + "\n");
const done = (code, out) => { out && console.log(out); p.kill(); process.exit(code); };
p.stdout.on("data", (d) => {
  buf += d;
  for (let i; (i = buf.indexOf("\n")) >= 0; ) {
    const m = JSON.parse(buf.slice(0, i));
    buf = buf.slice(i + 1);
    if (m.id === 1) {
      send({ method: "initialized" });
      send({ id: 2, method: "hooks/list", params: { cwds: [process.argv[2]] } });
    }
    if (m.id === 2) {
      const entries = m.result?.data ?? [];
      const errors = m.error ? [m.error] : entries.flatMap((e) => e.errors ?? []);
      if (errors.length) done(1, JSON.stringify(errors));
      done(0, JSON.stringify(entries.flatMap((e) => e.hooks ?? [])));
    }
  }
});
send({ id: 1, method: "initialize", params: { clientInfo: { name: "dotfiles-tests", version: "0" } } });
setTimeout(() => (console.error("codex hooks/list timed out"), done(1)), 20000);

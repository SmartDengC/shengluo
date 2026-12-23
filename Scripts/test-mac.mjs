import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const script = fileURLToPath(new URL("./test-mac.sh", import.meta.url));
const { status, signal, error } = spawnSync(script, process.argv.slice(2), { stdio: "inherit" });
if (error) throw error;
if (signal) console.error(`macOS tests terminated by ${signal}`);
process.exitCode = status ?? 1;

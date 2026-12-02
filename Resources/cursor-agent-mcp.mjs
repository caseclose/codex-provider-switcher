import { execFile } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";

const model = "composer-2.5";
const execute = promisify(execFile);
const textResult = (text, isError = false) => ({ content: [{ type: "text", text }], isError });

export function createCursorAgentServer({ dependencyDirectory, readKey, loadSDK }) {
  const require = createRequire(join(dependencyDirectory, "package.json"));
  const { McpServer } = require("@modelcontextprotocol/sdk/server/mcp.js");
  const { StdioServerTransport } = require("@modelcontextprotocol/sdk/server/stdio.js");
  const { z } = require("zod");
  const server = new McpServer({ name: "Cursor Agent", version: "1.0.0" });

  server.registerTool("delegate", {
    title: "Ask Cursor Agent",
    description: "Run a task with Cursor Composer 2.5 using the linked Cursor account. Call only when the user requests Cursor. Send the relevant context explicitly. Cursor returns analysis or proposed code. Apply changes through Codex's usual tools.",
    inputSchema: {
      task: z.string().trim().min(1).max(100_000).describe("Task and the relevant code or context to send to Cursor."),
    },
    annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true },
  }, async ({ task }, { signal: clientSignal }) => {
    const signal = AbortSignal.any([clientSignal, AbortSignal.timeout(285_000)]);
    let apiKey;
    let workspace;
    try {
      apiKey = await readKey(signal);
      if (!apiKey) return textResult("Set a Cursor user API key from the switcher's Cursor Agent row.", true);
      signal.throwIfAborted();
      const { Agent, JsonlLocalAgentStore, emptyFs } = await loadSDK();
      workspace = await mkdtemp(join(tmpdir(), "switcher-cursor-agent-"));
      await using agent = await Agent.create({
        apiKey,
        model: { id: model, params: [{ id: "fast", value: "false" }] },
        tools: [],
        local: {
          cwd: workspace,
          fs: emptyFs(),
          settingSources: [],
          store: new JsonlLocalAgentStore(join(workspace, "state")),
          enableAgentRetries: false,
        },
      });
      signal.throwIfAborted();
      const run = await agent.send(task);
      const cancel = () => { void run.cancel().catch(() => {}); };
      signal.addEventListener("abort", cancel, { once: true });
      if (signal.aborted) cancel();
      try {
        const result = await run.wait();
        signal.throwIfAborted();
        if (result.status !== "finished") {
          throw new Error(result.error?.message ?? `Cursor Agent ${result.status}.`);
        }
        if (!result.result?.trim()) return textResult("Cursor Agent returned no text.", true);
        return textResult(result.result.replaceAll(apiKey, "[redacted]"));
      } finally {
        signal.removeEventListener("abort", cancel);
      }
    } catch (error) {
      const detail = signal.aborted ? "Cursor Agent was cancelled or timed out." : String(error.message);
      return textResult(apiKey ? detail.replaceAll(apiKey, "[redacted]") : detail, true);
    } finally {
      if (workspace) await rm(workspace, { recursive: true, force: true });
    }
  });

  return { server, transport: () => new StdioServerTransport() };
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) {
  const [, , dependencyDirectory, service, account] = process.argv;
  if (!dependencyDirectory || !service || !account) throw new Error("Missing Cursor Agent settings.");
  const require = createRequire(join(dependencyDirectory, "package.json"));
  const { server, transport } = createCursorAgentServer({
    dependencyDirectory,
    loadSDK: () => require("@cursor/sdk"),
    readKey: async (signal) => {
      try {
        const { stdout } = await execute("/usr/bin/security", ["find-generic-password", "-a", account, "-s", service, "-w"],
          { encoding: "utf8", signal, timeout: 60_000 });
        return stdout.trim();
      } catch {
        signal.throwIfAborted();
        throw new Error("Could not read the Cursor API key. Check the Cursor Agent row and macOS Keychain access.");
      }
    },
  });
  await server.connect(transport());
}

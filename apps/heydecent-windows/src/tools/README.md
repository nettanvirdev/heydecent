# Tools

The Windows port of the Mac app's `Tools/` and `Skills/`: MCP servers (by URL or by command), OpenAPI specs (JSON or YAML) and the user's skills, as tools agents can call. Pure Rust, no Slint types.

## API

```rust
let tools = ToolRegistry::app();                 // %APPDATA%\HeyDecent\tools, Credential Manager, the app's skills
tools.set_observer(Box::new(|| { /* slint::invoke_from_event_loop(refresh) */ }));
tools.connect_idle();                            // at startup: connect enabled servers in the background
tools.wait_until_ready(Duration::from_secs(15)); // like the Mac's -ask: wait for some tools (or none to wait for)
```

Agents (the brain):

| | |
| --- | --- |
| `agent_tools()` | every usable tool, connecting what isn't yet (parallel); untrusted servers only offer read-only tools; plus `skill__read` |
| `ready_tools()` | the same, connected servers only, never waits (voice answers) |
| `call(&tool, &input)` | runs it; never fails: errors come back as `ToolCallResult { is_error: true }`; output cut at 40 000 chars; 120 s limit; a broken connection reconnects next time (failed servers retry after 30 s) |
| `summary()` | "Agents can use: Brave Search (web search), Docs API (3 tools)." |
| `skills().prompt_block()` | the skills section for the instructions (empty when there are none) |
| `relevant_servers(question, &tools)`, `search_tool(&tools)` | tool search: which servers to keep loaded; the user's web search tool. Built-in tools are recognised by `BUILTIN_PREFIX` (`win__`) |

Settings → Tools: `servers()`, `status(id)`, `tools_of(&server)`, `add(&draft)` (tests, saves only if it connects), `update(&draft, test)`, `add_without_testing(&draft)`, `remove(id)`, `set_enabled`, `set_trusted`, `reconnect(id)`, `secret(id, field)` and `pasted_spec(id)` (for the edit form), `ToolRegistry::open(&server, &secrets, spec)` (a probe: connects without saving). Form helpers: `shell_words`, `env_lines`, `one_line`.

Settings → Skills (`tools.skills()`): `skills()`, `folders()`, `SkillLibrary::suggested_folder()` (`%USERPROFILE%\.claude\skills`), `add_folder`, `remove_folder`, `import_archive` (.zip / .skill), `remove` (imported ones go to the Recycle Bin, others are switched off), `set_enabled`, `reload`.

## Files

| | |
| --- | --- |
| `%APPDATA%\HeyDecent\tools\servers.json` | the servers (no secrets), with the tools seen last time |
| `%APPDATA%\HeyDecent\tools\specs\<id>.json` | a pasted OpenAPI spec (JSON or YAML text) |
| `%APPDATA%\HeyDecent\tools\skills.json` | `{ "folders": [...], "disabled": [skill folder paths] }` |
| `%APPDATA%\HeyDecent\skills\` | imported skills (unzipped with Windows' own `tar.exe`) |
| Credential Manager | generic credentials `com.heydecent.tool-secrets:tool.<id>.<field>`, value UTF-8; fields `header.<name>`, `env.<NAME>`, `auth` |

## Threading

Every method blocks (a first `npx` run can take a minute): call from worker threads, never the UI thread. The registry is a cheap-clone handle (`Arc` inside) guarded by one mutex that's never held across I/O. The observer runs on whichever thread made the change. Stdio servers run without a window inside a job object, so they (and the node behind `npx.cmd`) end when disconnected, and when the app exits or crashes.

## Files here

`contracts.rs` (AgentTool, ToolCallResult) · `registry.rs` · `server.rs` (config, secrets, form helpers) · `mcp.rs` (JSON-RPC client, Streamable HTTP + SSE, stdio) · `openapi.rs` · `skills.rs` · `win.rs` (Credential Manager, job objects, Recycle Bin, saved PATH). `cargo test tools::` runs the ported self-tests, including a fake MCP server over HTTP (in-process) and over stdio (PowerShell).

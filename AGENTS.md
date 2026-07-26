<!-- This section is maintained by the coding agent via lore (https://github.com/BYK/loreai) -->
## Long-term Knowledge

For long-term knowledge entries managed by [lore](https://github.com/BYK/loreai) (gotchas, patterns, decisions, architecture), see [`.lore.md`](.lore.md) in the project root.
<!-- End lore-managed section -->

## Lat.md Knowledge Graph

This project uses [lat.md](https://www.npmjs.com/package/lat.md) to maintain a structured knowledge graph. Use it instead of broad file grepping to discover architecture, design decisions, and test specs.

### Before starting work

- Run `lat search "your question"` to find relevant sections
- Run `lat expand "user prompt with [[refs]]"` to resolve wiki links

### Commands

| Command                               | When to use                                                           |
| ------------------------------------- | --------------------------------------------------------------------- |
| `lat search "natural language query"` | Semantic search — find sections about a concept                       |
| `lat locate "Section Name"`           | Exact/fuzzy section lookup                                            |
| `lat section "file#Section"`          | View a section with its links and refs                                |
| `lat refs "file#Section"`             | Find what references a section                                        |
| `lat expand "prompt with [[refs]]"`   | Resolve [[wiki links]] in a prompt for agents                         |
| `lat check`                           | Validate all wiki links and code refs (run BEFORE finishing any task) |

### Post-task checklist (REQUIRED)

After EVERY task, before responding:

- [ ] Update `lat.md/` if you added or changed any functionality, architecture, tests, or behavior
- [ ] Run `lat check` — all wiki links and code refs must pass
- [ ] Do not skip these steps. Do not consider your task done until both are complete.

### Source code references

Annotate source code with `// @lat: [[section-id]]` comments to tie implementation back to knowledge graph concepts. The full section path is required when referencing test specs (e.g., `// @lat: [[testing#Test Specifications#Core#Toggle Roundtrip]]`).

For Rust code, use the full project-relative path in wiki links: `[[pluginizer-core/src/toggle.rs]]` not `[[toggle.rs]]`.

### Syntax primer

- **Section ids**: `lat.md/file#Heading#SubHeading`
- **Wiki links**: `[[target]]` or `[[target|alias]]` — cross-references between sections or to source code
- **Source code links**: `[[pluginizer-core/src/toggle.rs#disabled_path]]` — lat check validates these exist
- **Code refs**: `// @lat: [[section-id]]` — ties source code to lat.md concepts

### Pre-commit hook

A git pre-commit hook runs `lat check` automatically. This prevents commits with broken links or missing code refs.

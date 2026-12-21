# Global Rules

## Vendor-agnostic defaults

Operate identically regardless of which model or harness is running, and keep every repository portable across coding agents:

- **Instructions:** Use `AGENTS.md` as the single canonical repository instruction file instead of vendor-named files (`GEMINI.md`, `CLAUDE.md`, `.cursorrules`, `.github/copilot-instructions.md`). If a tool strictly requires a vendor filename in an existing repo, keep it as a one-line `@AGENTS.md` pointer rather than duplicating content.
- **Agent directories & docs:** Place repo-local skills, rules, and agent docs under vendor-neutral paths (`.agents/skills/<name>/SKILL.md`, `.agents/rules/`, `docs/agents/`). Keep vendor-specific local tool state (`.claude/`, `.gemini/`, `.cursor/`, `.opencode/`) out of repositories unless the project explicitly targets that tool.
- **Language, specs & code:** Refer to generic roles ("agent", "subagent", "LLM provider") in docs, specs, issues, ADRs, prompts, and comments rather than naming a specific vendor, harness, or model ID. Design AI integrations behind configurable provider/model interfaces instead of hardcoding a single vendor CLI, SDK, or model version, unless the component is explicitly an adapter for that vendor.
- **Portable paths:** Use project-relative paths or environment variables in committed docs, configs, and examples instead of user- or vendor-local paths (`~/.claude`, `~/.gemini`, `/home/<user>/...`).

## Git commits & PRs

- Use short, single-line Conventional Commits (e.g., `feat(scope): summary`, `fix: summary`) in all projects. Omit multi-line commit bodies unless explicitly requested.
- Omit AI/vendor attribution (`Co-Authored-By` trailers, "Generated with ..." footers) from commits and PR descriptions.

## Subagents

- Delegate independent work to parallel subagents as much as possible across all sessions.

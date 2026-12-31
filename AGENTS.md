# Aurora — AGENTS.md

Guía para cualquier persona o agente de IA que trabaje en este repositorio.

# AI Pull Request Policy Addendum

This addendum supplements the existing repository guidelines with mandatory policies for all AI agents and LLM workers.

## 1. Mandatory Rules

- **Never** execute `git push origin main`.
- **Never** commit directly onto `main`.
- **Never** push directly to `main`.
- **Never** force push over shared branches.
- **Never** merge a PR without human authorization.
- **Never** modify GitHub permissions or configurations to evade this policy.
- **Never create Micro-PRs or Multiple Branch/Merge cycles for small fixes**: Do NOT open separate Pull Requests or create new branches for tiny incremental edits, minor corrections, or intermediate steps during a task.
- **Single Task Branch & Consolidated PR**: All work for a feature or task must be conducted on **ONE single dedicated branch**. A Pull Request must ONLY be opened once the entire task/feature is completely finished and fully verified.

All changes must be made via independent branches.

## 2. Required Workflow

Before modifying code:

1. Run `git status`.
2. Identify the current branch.
3. Identify existing local changes.
4. Get the latest version of `main`.
5. Create a single work branch with `ai/`, `feature/`, `fix/`, or `chore/` prefix for the entire task.
6. Make all changes, iterations, fixes, and corrections exclusively within that same branch.
7. Run tests and verify the complete feature.
8. Review the final diff of all accumulated changes.
9. Commit all work logically within the branch.
10. Publish the branch ONLY when all work for the task is 100% finished.
11. Create a SINGLE Pull Request targeting `main` containing the full work scope.
12. Deliver the PR link.

**Do NOT perform iterative branch-merge loops.** Keep all iterations inside the original task branch until final delivery.

If an agent detects it is working directly on `main`, it must create a branch preserving existing changes. If unsafe, it must stop.

## 3. Branch Convention

Use:
- `ai/description`
- `feature/description`
- `fix/description`
- `security/description`
- `docs/description`
- `chore/description`

Example: `ai/update-authentication-module`

Do not use generic names.

## 4. Pull Request Requirements

All PRs must include:
- Descriptive title.
- Summary of changes.
- Justification.
- Affected files.
- Tests executed.
- Test results.
- Known risks.
- Pending review.

No automatic merging. Human review is mandatory as internal policy, though GitHub Free cannot enforce it technically.

## 5. Automation Scripts

- `Set-AIPullRequestPolicy.ps1`: Repository policy management
- `Get-AIPullRequestCompliance.ps1`: Compliance detection

## 6. Additional Controls

Investigate using a GitHub App or separate accounts for AI agents. Evaluate write permissions and per-repository access. Do not assume a GitHub App can prevent direct changes on its own if it has write permissions on `main`. Do not use personal accounts with administrative permissions as default agent credentials.

## 7. Auditing

Create periodic compliance reports recording:
- Repository.
- Branch.
- Commit author.
- Date.
- Associated PR.
- Whether the change followed the established flow.
- Whether there were direct commits to `main`.

Do not consider a direct commit as a PR simply because one was created later.

## 8. Implementation Phases

- **Phase 1**: Repository inspection and permissions.
- **Phase 2**: AGENTS.md and scripts design.
- **Phase 3**: Pilot in one repository.
- **Phase 4**: Validation.
- **Phase 5**: Mass distribution, with authorization only.

Do not modify any repository during the diagnosis phase.

## 9. Acceptance Criteria

- All eligible repositories have the policy documented.
- Agents work via branches.
- Agents create PRs instead of direct push to `main`.
- No merges without human authorization.
- Audit of direct commits.
- Technical limitations of GitHub Free are documented.
- It is not asserted that main technical protection exists when it does not.

# sha-branch-probe

A security probe: does GitHub reject branch names that look like commit SHAs across the creation paths a GitHub Actions workflow can use?

- **Spec:** [`docs/superpowers/specs/2026-05-25-sha-branch-creation-probe-design.md`](docs/superpowers/specs/2026-05-25-sha-branch-creation-probe-design.md)
- **Plan:** [`docs/superpowers/plans/2026-05-25-sha-branch-creation-probe.md`](docs/superpowers/plans/2026-05-25-sha-branch-creation-probe.md)
- **Report:** `results/REPORT.md` (local-only; not committed since `results/` is git-ignored)

## Headline finding

REST and GraphQL reject both 40-char and 64-char hex branch names. **`git push` only rejects 40-char names — 64-char SHA-256-shaped names are accepted, both from inside Actions and from a laptop with a PAT.** Verified with the `/branches/{name}` exact-match endpoint and with `git fetch origin <sentinel>` (which resolves to the branch tip).

## Re-running

```bash
# Actions context
gh workflow run probe --repo riley-head2011/sha-branch-probe

# Laptop context (active gh account)
REPO=riley-head2011/sha-branch-probe GH_TOKEN="$(gh auth token)" ./probe.sh laptop
```

## Cleanup

```bash
gh repo delete ornevo/sha-branch-probe --yes
gh repo delete riley-head2011/sha-branch-probe --yes
```

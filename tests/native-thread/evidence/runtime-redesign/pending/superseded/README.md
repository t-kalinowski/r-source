# Superseded heap-limit changes

These patches preserve the remaining edits from two development
worktrees. The combined runtime already contains their completed
successors in the series ending at `74569b84f9`. They are saved as
intermediate source records.

| Patch | Original base or prerequisite |
|---|---|
| `early-staged.patch` | `3a53e4af60` |
| `early-working.patch` | Apply after `early-staged.patch` |
| `promotion-staged.patch` | `5cdc3fca11` |

The saved patches matched the original staged and working diffs byte
for byte before the worktrees were cleaned. Use the combined source
for further implementation.

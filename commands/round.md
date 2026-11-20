---
description: Run a follow-up round on a review page after the PR author pushed or replied
argument-hint: <owner/repo/n>
---

Run a round for the review `$ARGUMENTS`, following the "Run a round" section of the review-page skill. First run `review-page setup status` and act on it as the skill's "Before anything else" section says. Then run `review-page round status $ARGUMENTS --json`; if it exits 1 the round is not due, so say why and stop. Post nothing to GitHub. When the round has new findings, run `review-page findings link --findings <its findings.json> --out <the same file> --key $ARGUMENTS` before you rebuild; when it refuses, say why and go on without links. After `round record`, run `review-page findings check $ARGUMENTS` and, for each new finding it lists, `review-page findings edit $ARGUMENTS <id> --steps-file <file>` (or `--behavior-claim no`), until it exits 0; exit 3 means it could not check, so say so.

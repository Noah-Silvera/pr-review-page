---
description: Run a follow-up round on a review page after the PR author pushed or replied
argument-hint: <owner/repo/n>
---

Run a round for the review `$ARGUMENTS`, following the "Run a round" section of the review-page skill. First run `review-page setup status` and act on it as the skill's "Before anything else" section says. Then run `review-page round status $ARGUMENTS --json`; if it exits 1 the round is not due, so say why and stop. Post nothing to GitHub.

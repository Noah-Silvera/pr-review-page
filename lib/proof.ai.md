# proof.rb

`Proof.combine(spec:, walk:, reading:, behavior_claim:)` is the pure rule `fix record` (`fix_command.rb`) uses to turn the proofs that a finding was fixed at a head into one verdict, written to `check/<id>`. It returns `{ verdict, decided_by, walk }`.

## The ladder, strongest first

1. **spec**: the finding's repro spec re-run at the new head against the run that reproduced the bug (`repro run --on fix`, `repro/<id>/fix.json`). Strongest because the same assertions ran red, then green.
2. **walk**: the reproduction steps walked on the review app at the new head (`fix walk`, `fixwalk/<id>`).
3. **reading**: Claude reading the diff. Weakest: it can argue, not show.

## Rules that look like bugs but are not

- **A finding without a behaviour claim is decided by the reading alone, whatever the rungs hold: `checked_in_diff`, or `looks_not_fixed` when the reader judged it unfixed.** There is nothing to run for a naming or structure finding, so the diff is the only proof there is. `looks_not_fixed` keeps the reading's rank (weakest, never `fixed`), so the ladder is unchanged; it only stops an unfixed one reading as handled on the page, and its reason is the reading text, which `fix record` requires. The reverse is invalid: a behaviour finding with reading `checked_in_diff` raises (`fix record` refuses it first).
- **Decisive means a verdict-bearing result.** Spec: `fixed`, `partly`, `not_fixed`. Walk: `fixed`, `not_fixed`. `cant_tell` and `none` decide nothing.
- **The decider is the spec if decisive, else the walk.** The verdict is its status and `decided_by` names it.
- **The reading never says fixed on its own.** With no decider the verdict is `looks_fixed`, `looks_not_fixed` or `cant_tell` (`decided_by` `[]`), never `fixed`: a reading can be wrong in exactly the way the ladder exists to catch.
- **A disagreement is `conflict` and is never resolved.** Spec against walk (`fixed` vs `not_fixed`, either way round) gives `decided_by: [spec, walk]`; the decider against the reading (`fixed` vs `looks_not_fixed`, `not_fixed` vs `looks_fixed`) gives `[decider, reading]`. Picking a winner hides the disagreement, which is the failure the ladder is for; the human settles it.
- **`partly` never conflicts.** It already says "not all of it", so it cannot contradict a walk or a reading in either direction.
- **`walk` is `not_needed` only when the spec decided and no walk exists at this head**; every other walk status is kept as given, so a walk that disagreed or could not tell stays visible.

## What `fix record` feeds it

- The spec rung reads `repro/<id>/fix.json` for the resolved head only. A check at another head is `none`: the spec rung never re-runs the old commit and never touches `repro/<id>.json`.
- Without that check, the spec rung is the finding's `reproduction/<id>-<name>` docs that hold a `fix[<head>]` result (`reproduction fix`): one decisive result is the status, two different ones are `partly`, only `cant_tell` is `cant_tell` (`Reproduction.fix_result`). The rung also lists each reproduction's result. A spec check, when there is one, always wins.
- The walk rung is `fixwalk/<id>` only when its `head` is the resolved head, else `none`.
- `check/<id>` holds the latest check only; a new `fix record` replaces it.
- The head must be one the page has (its commits or its head). After the PR moved, a rebase-only push included, the page has to be rebuilt first; the refusal names the page's head and prints the `build --previous` and `publish --replace` commands, because a round that found nothing new tends to skip its rebuild.
- It refuses dropped findings, GitHub comments, findings resolved on GitHub (resolved stays resolved) and a reading that does not fit the finding's `behavior_claim`. A finding with no `behavior_claim` (a page built before it existed) takes either reading, and the reading says which it is.

## What `fix plan` decides

`FixPlan.plan` (`fix_plan.rb`) lists, for one head, the findings still to check and the one command to run for each, so the session never picks the order. It skips dropped findings, praise, `source: github` and Done findings (a thread resolved on GitHub is Done until someone else replies), and findings raised at that head (`raised_at`, which `build` and `round record` stamp on a new finding doc): a round's findings are seeded before its fix check, and a check at the head they were raised at has no fix to see, so a no-claim reading would pass as `checked_in_diff`. It counts those in `raised_at_head`. The first match wins:

1. **A `check/<id>` at the head exists:** done and not listed, except: a fix walk at the head that the check does not include (its walk rung is `none` or `not_needed`, so it was recorded before the walk) is `read` again; and a `conflict` decided by spec and reading with no fix walk at the head, steps present and the review app running the head: `walk`, because a walk is the only proof left that can settle it.
2. **No behaviour claim (`behavior_claim == false`):** `read`. Nothing to run.
3. **Spec-capable (reproduced, not a removal repro, `expect.subject == fail`) and no fix check at the head:** `spec`. The strongest rung comes first. A finding with no such repro but a reproduced `reproduction` doc is spec-capable too; its command names the reproductions to re-run and the `reproduction fix` line to record each result. A reproduction's fix result at the head counts as the fix check.
4. **No repro or reproduction of any kind, behaviour, `tag == blocking`:** `write-repro`. Only blocking findings earn the cost, and any record (even `not_reproduced` or `not_attempted`) means someone already tried: move on.
5. **A decisive fix check at the head (`fixed`, `partly`, `not_fixed`):** `read`. The spec decided; a walk adds nothing unless the reading disagrees, which rule 1 catches next round.
6. **Reproduction steps, a review app running the head and no fix walk at the head:** `walk`.
7. **Otherwise:** `read`.

- **Done findings are skipped** (`lifecycle.rb`), and `fix walk` and `fix record` refuse them with "Reopen it there first", because Done stays done until a person reopens it on the page.

`read` is always last because every finding gets a recorded verdict, and `fix record` is what writes it. A missing `behavior_claim` counts as behaviour. The review app is usable only when `review/meta`'s `pr.review_app` has a `url` and its `sha` is the head.

# proof.rb

`Proof.combine(spec:, walk:, reading:, behavior_claim:)` is the pure rule `fix record` (`fix_command.rb`) uses to turn the proofs that a finding was fixed at a head into one verdict, written to `check/<id>`. It returns `{ verdict, decided_by, walk }`.

## The ladder, strongest first

1. **spec**: the finding's repro spec re-run at the new head against the run that reproduced the bug (`repro run --on fix`, `repro/<id>/fix.json`). Strongest because the same assertions ran red, then green.
2. **walk**: the reproduction steps walked on the review app at the new head (`fix walk`, `fixwalk/<id>`).
3. **reading**: Claude reading the diff. Weakest: it can argue, not show.

## Rules that look like bugs but are not

- **A finding without a behaviour claim is `checked_in_diff`, decided by the reading, whatever the rungs hold.** There is nothing to run for a naming or structure finding, so the diff is the only proof there is. The reverse is invalid: a behaviour finding with reading `checked_in_diff` raises (`fix record` refuses it first).
- **Decisive means a verdict-bearing result.** Spec: `fixed`, `partly`, `not_fixed`. Walk: `fixed`, `not_fixed`. `cant_tell` and `none` decide nothing.
- **The decider is the spec if decisive, else the walk.** The verdict is its status and `decided_by` names it.
- **The reading never says fixed on its own.** With no decider the verdict is `looks_fixed`, `looks_not_fixed` or `cant_tell` (`decided_by` `[]`), never `fixed`: a reading can be wrong in exactly the way the ladder exists to catch.
- **A disagreement is `conflict` and is never resolved.** Spec against walk (`fixed` vs `not_fixed`, either way round) gives `decided_by: [spec, walk]`; the decider against the reading (`fixed` vs `looks_not_fixed`, `not_fixed` vs `looks_fixed`) gives `[decider, reading]`. Picking a winner hides the disagreement, which is the failure the ladder is for; the human settles it.
- **`partly` never conflicts.** It already says "not all of it", so it cannot contradict a walk or a reading in either direction.
- **`walk` is `not_needed` only when the spec decided and no walk exists at this head**; every other walk status is kept as given, so a walk that disagreed or could not tell stays visible.

## What `fix record` feeds it

- The spec rung reads `repro/<id>/fix.json` for the resolved head only. A check at another head is `none`: the spec rung never re-runs the old commit and never touches `repro/<id>.json`.
- The walk rung is `fixwalk/<id>` only when its `head` is the resolved head, else `none`.
- `check/<id>` holds the latest check only; a new `fix record` replaces it.
- It refuses dropped findings, GitHub comments, findings resolved on GitHub (resolved stays resolved) and a reading that does not fit the finding's `behavior_claim`. A finding with no `behavior_claim` (a page built before it existed) takes either reading, and the reading says which it is.

# findings_export.rb

`review-page findings export <key> --out <file>` writes a findings file that `build --findings` accepts, read from the page server alone. The plugin never keeps the file the page was built from: the review writes it into the session's working directory, `build` keeps neither a copy nor its path, and each host has its own state directory while they share one server. The server holds every finding as a doc, so it is the one source every host can reach.

## What goes in

- `pr`: `repo` and `number` from `review/meta`.
- `commits`: the meta's commits that have a verdict, as `{sha, verdict}` (`docs/findings.md`: one entry per commit the review has a word on). Rewritten commits keep no verdict on the meta, so none are exported.
- `findings`: every `findings` doc with `source: claude` except `dropped-<n>`, in `FixPlan.order` (f1.., then r1-f1..). That includes round findings and every decision (open, approved, post_now, parked, finalized, dropped). GitHub comments (`source: github`) and the reviewer's own comments (`source: reviewer`, ids `n-...`) are left out. Fields are the ones `Build#finding_doc` and `round record` copy from a findings entry, plus `commit`, `line_text` and `fingerprint`. Nil fields are dropped, since the schema refuses a present `ask_starters` or `reproduction_steps` that is not the right type. Page-side state (`decision`, `body`, `finalized`, `round`, ...) is not exported: `publish --replace` keeps the live docs, so the file only has to carry the finding fields.
- `reproductions`: each `reproduction/<id>-<name>` doc of the finding, minus `finding` and `at` (the runner's and the walk's too). Screenshots come from their `walk/` docs and are written to `<file stem>-screenshots/<walk doc id>.<ext>` beside the file, referenced relative to it, as `Reproduction.absolute` reads them. This is what lets a `root_cause_basis: proven` finding pass the schema.
- `dropped`: the `dropped-<n>` docs in number order, since `build` gives ids by position.

`Schema.problems` runs on the result. A problem (an old doc with no `behavior_claim`, say) refuses with the list, and nothing is written.

## Lines

`build` reads a finding's `line` as a line of the PR's head at build time and stores `Anchor.commit_line(head, commit text, line, patch)`, a line of the commit's file, with `line_basis: commit`. The export inverts that against the head `build` will use: the PR's current head from GitHub, not the page's head, because a round rebuilds after the author pushed. Texts and patches are fetched the way `build` fetches them (`text_at` at the commit and at the head, `commits/<sha>` for the patch), so both sides see the same input.

`commit_line` is not one-to-one, so the export tries head lines and keeps the first that `commit_line` maps back to the doc's line: head lines whose text is the doc's `line_text` (nearest to the guess first), then `map_line(commit text → head)`, then the doc's line itself (it may only be read as a commit line), then the guess ±5. It runs the same function `build` runs, so any line it writes is one `build` puts back in the same place.

Written as is, with no inversion:

- A doc without `line_basis`: legacy docs and round findings. Their `line` is the head line they were given, which is what the original file held. `publish --replace` then repairs them to the commit basis, as it would have with the original file. A round finding therefore gains `line_basis: commit`, and its line moves only when its commit is not the head.
- A doc whose commit the PR no longer has (force-pushed away): `build --previous` uses the line as is.
- A doc on the head commit, or whose commit and head texts are equal: `commit_line` is the identity there.

Not invertible: the commit's line has no head line mapping back to it. This happens when the line was removed at the head and no candidate is read as that commit line. The usual case is the author deleting the flagged line, together with its neighbours, all added by the same commit. The export then writes the candidate whose rebuild lands nearest, and warns: `<id>: no line of <file> at the PR head <sha> maps back to line <n> of <commit>; exported line <h>, which a rebuild puts on line <m>, and publish --replace re-anchors the doc there`. Rebuilding from the original file can move the doc in this case too, because its head line now names other code. Only a findings-file field that gives a commit line directly could avoid it.

Ruled-out candidates keep their head line, moved to the current head's line with the same text when `Anchor.relocate` finds one. A replace never rewrites a candidate that already has `line_text`.

## Fingerprint

A replace refuses an incoming finding whose fingerprint (file + normalised subject) differs from the page doc's (`FindingIdentity.collisions`). The export writes the live subject, which the reviewer may have edited, so it also writes the doc's `fingerprint`, and `build` keeps a carried one (`FindingIdentity.carried`). Round findings have none, and the check skips them.

## Exit codes

0 written. 1 refused: no `--out`, no page for the key, a broken schema, or a screenshot missing from the page. 3 could not check: the server is unreachable or GitHub failed (`main.rb` maps `Site::Unreachable` and `GitHubError`).

The race: if the author pushes between the export and the build, the build's head is not the one the export inverted against. Export again right before building.

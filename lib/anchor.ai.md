# anchor.rb

Line arithmetic between versions of a file: `map_line` (diff-based), `relocate` (legacy), `follow` and `head_to_commit` (commit-basis docs), and `commit_for` (the PR commit that last touches a head line), shared by `findings reanchor` and `placement.rb`.

## The doc-line invariant

A finding doc's `line` is a line of its `commit`'s version of the file, and `line_text` is that line's text. Docs written under this rule carry `line_basis: 'commit'`. `findings.json` still gives `line` as a PR head line (the skill schema); `Build#finding_doc` converts it with `commit_line(head_text, commit_text, line, patch)`: `head_to_commit`, and when the head reading and a commit-line reading disagree the commit-line one only if the commit's patch added that line and not the mapped one. `findings export` inverts it by trying head lines through the same `commit_line` (`findings_export.ai.md`), so both sides share one rule.

A doc with `side: LEFT` is on a line the commit removed: `line` is a line of the commit's parent version and `line_text` is the removed text. `findings reanchor` and placement leave it alone, and `removed_lines(patch)` (old line → text of each `-` row) is how sync finds it in the pull request's net diff.

A ruled-out candidate (`Build#dropped_doc`) has no commit: its `line` is a PR head line, and build stores that head line's text as `line_text` with `line_basis: 'head'` (neither when the line is not in the head). Sync relocates it by that text like a legacy doc, so a candidate the reviewer restores can post; when the text is no longer in the head exactly once, the problem names the text and the `findings edit --line` fix, not a rebuild.

Rewritten (force-pushed away) commits keep the old behaviour: the line is used as is and no `line_basis` is set. `findings reanchor` and `findings edit --line` convert head lines the same way and set `line_basis`.

## Why sync does not auto-move legacy docs

Docs without `line_basis` were built with a head line read in the commit's file, so the saved text is the wrong line when a later commit inserted lines above. They are self-consistent: doc line plus text maps cleanly onto a neighbouring head line, so a smarter `relocate` would post them on the wrong line with no warning. Sync keeps `relocate` for them and reports "saved by an older plugin" when it fails.

## The replace repair

`publish --replace` rewrites a legacy doc's `line`, `line_text` and `line_basis` from the fresh build when the commit is the same. Not repaired: dropped, finalized, GitHub-sourced, `line_set` (edited by `findings edit --line`), rewritten, and pending or posted on GitHub. A doc whose commit changed (reanchored earlier) is left alone. A candidate published before build stored head line text (no commit, no `line_text`) gets `line_text` and `line_basis: 'head'` from the build, whether still ruled out or restored, but only when the build's doc at that id has the same file, line and subject, since `dropped-<n>` ids are positional.

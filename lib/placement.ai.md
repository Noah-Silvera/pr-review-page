# placement.rb

Says where the code of an item left on a force-pushed-away commit lives now, as display-only `place/<collection>_<id>` docs. `findings place` (`FindingsPlace`) writes them; `publish --replace` runs it after the page is replaced and before the sync unless `--no-place`. `threads` and `answer` (`Commands.moved`) compute the same placement live for the threads they print or answer, so a session reads the code where the line is now even when no place doc was written yet.

## The rule

Items: findings (not dropped; posted, pending and GitHub-sourced ones too) and threads (not resolved) whose commit is not in `data['commits']`, except those on a removed line (`side: LEFT`): their line numbers are lines of the old file, so relocating them by text in a current commit would put them on an unrelated line, and they show as outdated instead. Their line text is the finding's `line_text`, else the old commit's blob at `line`; a thread's is the old blob at `anchor.start`.

1. `Rewritten.pairs` pairs the old commit with a current one.
2. Paired and the paired commit's file holds the text (`Anchor.relocate`): `how: paired`, that commit and line.
3. Else the text exactly once in the head file: the commit `Anchor.commit_for` names for that head line, with the line converted by `Anchor.head_to_commit` as `findings reanchor` does: `how: blame`.
4. Else `outdated: true`, with the paired commit or nil: `how: paired` or `none`.

## Why place docs never change the item

An item's own `commit` and `line` are what sync and the GitHub anchor use; moving them is `findings reanchor`'s job and changes what is posted. A place doc only tells the page where to show the item, so it can be wrong or stale without anything reaching GitHub, and is deleted once its item is on a current commit or gone.

## Why pairing is title-first, then overlap of at least half

A force-push usually keeps titles, and a title that names exactly one current commit is the cheapest sure answer. When titles changed or repeat, the changed lines (`path`, sign and text of each patch row) are the next best evidence: Jaccard of at least 0.5, and strictly above the runner-up so a tie pairs nothing. A wrong pair would show an item on an unrelated commit, which is worse than showing it as outdated. A title pairs a current commit once; overlap pairs may share one.

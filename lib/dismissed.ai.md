# dismissed.rb

`Dismissed.match?(finding, docs)` is true when `docs` (the `data` of a page's `findings` docs) holds a dismissal of the same issue: the same `file` and the same normalized `subject` (lowercase, punctuation and runs of whitespace collapsed). An empty subject never matches, and a missing `file` or `subject` does not raise.

## What counts as a dismissal

A doc is one when all hold: `source` is not `github`, `decision` is `dropped`, `dropped_at` is set, and `deleted_on_github_at` is nil.

- Claude's own page findings (`source: claude`) and the reviewer's (`source: reviewer`) both count; imported GitHub comments do not (their subjects come from the comment body, and Dismiss on them means "not my concern").
- A candidate Claude ruled out while reviewing has `decision: dropped` and no `dropped_at`, so it is never a dismissal (`lifecycle.ai.md` reads `dropped_at` the same way).
- Restore on an own finding writes `{decision: 'open', deleted_on_github_at: null}` and leaves `dropped_at` behind, so `decision` has to be `dropped` too.
- Sync's `comment_gone` sets `dropped` and `deleted_on_github_at` without touching `dropped_at`, so a finding dismissed, restored, finalized and then deleted on GitHub is not a dismissal.

## Where it is applied

`Commands.replace_ops` drops an incoming `findings` op that matches a dismissal already on the page, and `Round.record` drops a matching new finding before it writes the `r<N>-f<k>` docs (a round's findings normally reach the page through `publish --replace` first, so `replace_ops` is the one that decides; `record` covers a record run without the rebuild). Nothing is reported: the reviewer dismissed it. A skipped round finding leaves a gap in the `r<N>-f<k>` ids; `findings edit` on that id refuses with "no such finding". The key ignores `line`, so a generic subject repeated on another line of the same file is suppressed too; Restore undoes a wrong match. Fuzzy repeats (same issue, other words) are not caught.

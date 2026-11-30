# pushes.rb

Records each push of the PR as one entry of `pushes/log`, and keeps every commit version the page has seen as `pcommit/<sha>` docs. `Sync` runs it through `PushRecorder` on every run; `Pushes` itself is pure.

## The rule

1. An empty log starts with an `opened` push: the first force-push event's `before`, else the head. Each force-push event whose `after` is not yet a recorded head appends a `force_push` (`source: timeline`). The `opened` push takes the pull request's `createdAt`. A head that is still not the last recorded one appends a `push` (`source: seen`, `at` is the sync time).
2. `changes` compares a push's commits with the previous push's. Same sha is `unchanged`; a pair from `Rewritten.pairs` is `rebased` when the changed-lines sets are equal, else `rewritten` with the rows only the new commit has (`plus`) and only the old one has (`minus`); no pair is `new`. A commit whose files are gone compares by title only, with `plus` and `minus` nil. Every entry also carries `message_changed`: true or false when the commit and its counterpart (the paired old commit, or the same sha) both have a stored `message` (compared stripped), nil otherwise, so a push recorded before messages were kept never claims a change. The page's `changes()` twin is pinned to the same answers by `test/fixtures/pushes_changes.json`.
3. Commits come from `pulls/<n>/commits` for the head and `compare/<base>...<before>` for an earlier head. A compare GitHub refuses (it forgot the head) leaves that push's `commits` empty and adds a `pushes:` problem; the sync goes on.
4. Each commit's full message (`commit.message` of the GitHub listing) is kept in the log's `commits` and in new `pcommit/` docs. A commit already stored without a message takes the listed one for the log only; the old doc is not rewritten.
5. A commit's files come from a stored `pcommit/` doc, else the page's `commits`/`rewritten_commits`, else `commits/<sha>`, which is then saved as a `pcommit/` doc.

## Why

GitHub drops the commits of a force-pushed-away head, and only the timeline says the push happened. Keeping each version's patch when first seen is the only way to show later what a force-push changed. A sync with nothing new costs one timeline query, because the log is only extended, never recomputed.

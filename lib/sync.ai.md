# sync.rb

Only the rules for what reaches GitHub in public and the finalize state sync writes back. The rest of sync is described in `schema.ai.md` and `lifecycle.ai.md`.

## Public apply

1. `--apply public` runs only after `--apply private` has nothing left, and only with `--confirm <hash>` equal to the preview's `public_hash`, so the text that posts is the text that was shown.
2. A finding that claims behaviour and has neither reproduction steps nor a `reproduction` record that ran (the runner's included) (`Evidence.missing?`) is unproven. `refuse_public!` refuses when any finding the apply would publish is unproven, unless `--allow-unproven` names exactly that set. A missing or extra id refuses too, naming the difference, so a list written before the findings changed cannot let a new one through.
3. The snapshot problem for an unproven finding names the override; the refusal message keeps its own wording.

Rules 2 and 3 and the steps problems apply only when the page's reproduction rule is on: `pr.reproductions` in `review/meta`, the repository's `reproductions` key when the page was built. A page built before 1.1.0 has no such field and keeps the rule (`Evidence.rule_on?`). With it off, nothing is unproven, so `--allow-unproven` must be empty.

## Finalize on match

When sync matches the reviewer's own pending GitHub comment to a finding, it sets `approved` and also `finalized` / `finalized_at`, as the page's Finalize does. When that comment goes away (the review was discarded, or the reviewer deleted it), the finding is unlocked again, so nothing out of the review stays locked. Comments matched before this rule stay linked and are never matched again, so they keep `finalized` unset.

Replies have no match step (a reply is linked only when sync itself adds it), so sync never finalizes one: adding a reply to the pending review and finalizing it stay separate, as they do for comments sync adds (Noah, 2026-11-30). When a linked reply goes away (review discarded, or the reviewer deleted it), sync clears `reply_finalized` / `reply_finalized_at` on the assess doc, so nothing out of the review stays locked.

## Removed lines

A finding with `side: LEFT` is on a line the commit removed: its `line` is a line of the commit's parent version and `line_text` is the removed text. GitHub takes a comment on a removed line only as `side: LEFT` with a line of the pull request's base file that its net diff removes, so `anchor_for` finds that line in `state['removed']` (each file's `Anchor.removed_lines`): the finding's own number when that line has the same text, else the one removed line with that text. Several identical removed lines, or none (a later commit restored or changed it), is a problem and no action, never a guess. The action carries `side: 'LEFT'` (so it is part of the confirm hash), `add_to_review` and `post_single` send it, and the preview says "(removed line)". The thread's `diffSide` is read so a pending LEFT comment matches only a LEFT finding; imported GitHub comments are still read as new-file lines.

## Top-level replies

A reply to a top-level comment (an issue comment, or the body of a submitted review) is an `assess` doc with `comment: issue-<id>` or `review-<id>` instead of `thread`; the page writes it from the "Reviews on GitHub" card. GitHub has no pending-review slot for it, so an approved one plans `post_comment`, a public action: it posts at `--apply public` with the confirm hash, never at `--apply private` and never by itself. `post_comment` sends the body to the issue comments endpoint, links the new comment in `gh_reply/<id>`, and from then on sync looks the link up among the pull request's issue comments; a deleted one sets the reply back to open, as a deleted line reply does. A Post review go with nothing in the review (event COMMENT, a blank summary, no pending comments and no private action left) plans no `submit_review`, since GitHub refuses an empty comment review; the request counts as handled once no public action is left, so the `post_comment` and `post_single` actions it came with post first. The snapshot's `comments` lists the top-level comments the card shows: humans only (no `Bot` author, no `[bot]` login), with `key`, `author`, `body`, `url` and `created_at`; reviews with an empty body are left out of it but stay in `reviews`.

## Pre-existing findings

A finding tagged `pre-existing` is a problem already on the base branch. `anchor_for` holds it with a problem, and plans no action, unless its body contains `(pre-existing)`, so the label on GitHub always says it is not the PR's to fix; the wording past the decoration is the review skill's, not the core's. Out of the diff, the decoration stays first and `Line N:` follows it (`**issue (pre-existing):** Line 12:`), where other findings start with `Line N:`. `fix plan` leaves these findings out, since no fix is expected.

Any finding in a file the pull request does not change is a problem, not an action: GitHub takes no file comment there. The message says to write it into the review summary, as for a finding with no file and line.

## Why

- The reviewer decides whether a finding without a reproduction posts: the page's Post review prompt names those ids and is the reviewer's go. The exact-set rule keeps that decision tied to the findings she saw.
- A matched comment is already in the GitHub pending review, so the page must treat it like a finalized finding.

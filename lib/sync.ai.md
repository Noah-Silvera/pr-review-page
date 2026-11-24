# sync.rb

Only the rules for what reaches GitHub in public and the finalize state sync writes back. The rest of sync is described in `schema.ai.md` and `lifecycle.ai.md`.

## Public apply

1. `--apply public` runs only after `--apply private` has nothing left, and only with `--confirm <hash>` equal to the preview's `public_hash`, so the text that posts is the text that was shown.
2. A finding that claims behaviour and has neither reproduction steps nor a repro that ran (`Evidence.missing?`) is unproven. `refuse_public!` refuses when any finding the apply would publish is unproven, unless `--allow-unproven` names exactly that set. A missing or extra id refuses too, naming the difference, so a list written before the findings changed cannot let a new one through.
3. The snapshot problem for an unproven finding names the override; the refusal message keeps its own wording.

## Finalize on match

When sync matches the reviewer's own pending GitHub comment to a finding, it sets `approved` and also `finalized` / `finalized_at`, as the page's Finalize does. When that comment goes away (the review was discarded, or the reviewer deleted it), the finding is unlocked again, so nothing out of the review stays locked. Comments matched before this rule stay linked and are never matched again, so they keep `finalized` unset.

## Why

- The reviewer decides whether a finding without a reproduction posts: the page's Post review prompt names those ids and is the reviewer's go. The exact-set rule keeps that decision tied to the findings she saw.
- A matched comment is already in the GitHub pending review, so the page must treat it like a finalized finding.

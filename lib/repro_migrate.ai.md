# repro_migrate.rb

`review-page repro migrate --key <owner/repo/n> | --all [--apply]` moves a page's runner records
from the old `repro/<id>` docs to `reproduction/<id>-runner` docs (the format 1.3.0 writes).
Without `--apply` it is a dry run: it prints what it would write and writes nothing.

Per page, in this order:

1. Build every new doc in memory from the `repro` doc, with `Reproduction.runner_doc`, merging the
   local `fix.json` from `<state dir>/repro/<id>/fix.json` when this machine has the runner's
   folder. A page whose runner ran elsewhere migrates without fix results, and the dry run says so
   per record ("no runner folder on this machine").
2. Refuse the page when a converted entry fails `Reproduction.entry_problems`, or when a
   `-runner` doc already exists and its `runner_record` differs (ignoring `at`). An existing doc
   that says the same is kept, its fix map merged.
3. Compare `FindingsCheck.report` and `FixPlan.plan` (at the head in `review-data.json`) on the
   live docs and on the `After` view: the same docs with `repro` gone and the new docs in. Any
   difference refuses the page, so a migration can never change what `findings check` lets post
   or what the fix plan asks for.
4. With `--apply`: re-render the page (`Commands.publish_page`) first, so the page's HTML reads
   the new docs before they exist; then one `site.write` sets every new doc and deletes every
   `repro` doc, each with `if_version`. The write is all or nothing, so no moment has a finding
   with neither doc. A version conflict refuses the page with nothing written; run it again.

A second run finds no `repro` docs and says "nothing to migrate". `--all` walks the local state
dirs (`State.all`) and skips a key with no page. Exit 1 when any page was refused.

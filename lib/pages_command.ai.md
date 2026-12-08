# pages_command.rb

`review-page pages refresh [--dry-run]` puts this version's page code on every page that has older
code. A page stores the `index.html` it was published with, so a change to `lib/page/` reaches an
existing page only when its page code is replaced; `publish --replace --page-only` does that for one
page, this does it for all of them.

- `Commands.page_current?(site, key)` renders this version's `index.html` and compares it with the
  page's stored one. The render depends only on the pull request number, and the highlighter's file
  name carries its content hash, so equal text means current page code.
- It walks the local state dirs (`State.all`), like `repro migrate --all`. A key with no page is
  counted as "without a page"; a page with no `review-data.json` is refused. Exit 1 when any page was
  refused.
- A stale page is re-rendered with `Commands.publish_page`, which writes no doc: decisions,
  comments and reproductions stay as they are. A browser that has the page open keeps the old code
  until it reloads.

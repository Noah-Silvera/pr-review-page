# pr-review-page

A Claude Code plugin that turns a pull request review into a private, editable page. The
reviewer reads each finding beside the code, edits the comment, asks Claude about any line, and
decides what to post; the plugin then makes GitHub match those decisions, adding to the
reviewer's pending review and posting only on an explicit go.

## Install

The repository is private, so your GitHub account needs read access to it.

```
claude plugin marketplace add https://github.com/Noah-Silvera/pr-review-page
claude plugin install pr-review-page@pr-review-page
```

The first command that needs the review server downloads its executable from this repository's
releases and checks it against the checksum in `server.json`.

## Set up

Start a Claude Code session after installing. The plugin's session hook notices it has not been
set up and Claude walks you through the options one at a time: auto-update, where the server
listens, a service so page links survive restarts, backups, and per-repository settings such as
reproductions. Everything has a working default, so you can skip any of it. `review-page config
show` lists every setting and where its value comes from.

## Use

- `/pr-review-page:review <PR>` reviews a pull request end to end and publishes the page.
- `/pr-review-page:round <PR>` runs a follow-up round after the author pushes or replies.
- Ask Claude to "sync the review" to bring GitHub and the page in line.

## Bring your own review

The plugin does not decide what a review looks for. Whatever reviews the pull request writes a
`findings.json`, and the plugin builds the page from it:

- `docs/findings.md`: the findings file.
- `docs/reproductions.md`: how a finding records what was run to show it is real.
- `docs/relations.md`: the optional feed command behind the page's Related tab, with a worked
  example in `examples/`.

## Develop

See `AGENTS.md` for the layout, the two test suites and the version rule.

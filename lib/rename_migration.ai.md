# rename_migration.rb

Moves the folders of the plugin's former name (`framework-review-page`) to `pr-review-page`, from 1.0.0 on.

- **Once, first thing.** `main.rb` calls `RenameMigration.run` before the hook, the extensions and the setup gate, so every command, the SessionStart hook included, finds the new folders. Each base honours its `XDG_*_HOME` variable, else `HOME`. Once the old folders are gone it costs three `stat`s.
- **Tests.** Anything that runs `main.rb` moves the folders its environment points at, so every test that spawns the CLI sets all three `XDG_*_HOME` variables to a temporary folder, and `run_all.rb` points `HOME` at one and clears them. Without that, a test run moves the developer's real folders.
- **Both folders.** When the new folder already exists, every old entry whose name is free moves in, whole subtrees at once; the new folder wins every clash, nothing is overwritten, and the clashing old files stay where they are. A warning on stderr names them once per process. The fold runs under an exclusive `flock` on the new folder.
- **The service.** The port lives in `state_dir/port`, so it moves with the folder. `Serve#refresh_service` (the SessionStart hook) and `serve install` call `Service#retire_former` first: it stops and deletes `framework-review-page.{socket,service}` or the `com.framework.review-page` launch agent, before anything waits for the port, then installs the new units, labelled `pr-review-page`.

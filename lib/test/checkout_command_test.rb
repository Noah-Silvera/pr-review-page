require_relative 'repro_fixture'
require_relative '../checkout_command'

class CheckoutCommandTest < Minitest::Test
  include ReproFixture

  Refused = GenerateReviewArtifact::Commands::Refused
  Usage = GenerateReviewArtifact::ReproUsage
  Checkout = GenerateReviewArtifact::CheckoutCommand

  class StubGitHub
    def initialize(sha, ref = 'feature') = (@pull = { 'head' => { 'sha' => sha, 'ref' => ref } })

    def rest(_path, **) = @pull
  end

  def setup
    setup_repro
    @work = File.join(@tmp, 'work')
    sh('git', 'init', '-q', '-b', 'main', @work)
    @first = commit(@work, 'a.txt' => "one\n")
    @origin = File.join(@tmp, 'origin.git')
    sh('git', 'init', '-q', '--bare', @origin)
    sh('git', '-C', @work, 'push', '-q', @origin, 'HEAD:refs/heads/main')
    @head = commit(@work, 'a.txt' => "two\n")
    sh('git', '-C', @work, 'push', '-q', @origin, 'HEAD:refs/pull/7/head')
    @clone = File.join(@tmp, 'clone')
    sh('git', 'clone', '-q', @origin, @clone)
    @checkout = File.join(@state.dir, 'checkout')
  end

  def teardown = teardown_repro

  def commit(root, files)
    put(root, files)
    sh('git', '-C', root, 'add', '-A')
    sh('git', '-C', root, 'commit', '-q', '-m', 'c')
    sh('git', '-C', root, 'rev-parse', 'HEAD').strip
  end

  def up(ref = KEY, *flags, sha: @head, start: @clone) = capture_io { Checkout.run(['up', ref, *flags], github_for: ->(_repo) { StubGitHub.new(sha) }, start:) }.first

  def finish(start: @clone) = capture_io { Checkout.run(['finish', KEY], start:) }

  def record = JSON.parse(File.read(File.join(@state.dir, 'checkout.json')))

  def write_config(review)
    file = File.join(ENV['XDG_CONFIG_HOME'], 'pr-review-page', 'config.json')
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, JSON.generate('repos' => { 'acme/shop' => { 'review' => review } }))
  end

  def command_config(**keys) = write_config({ 'checkout' => 'command' }.merge(keys.transform_keys(&:to_s)))

  def script(name, body)
    path = File.join(@tmp, name)
    File.write(path, "#!/bin/sh\n#{body}\n")
    File.chmod(0o755, path)
    path
  end

  def made_directory
    target = File.join(@tmp, 'made')
    FileUtils.mkdir_p(target)
    target
  end

  def test_up_adds_a_detached_worktree_at_the_pull_request_head
    out = up

    assert_equal "#{@checkout}\n", out
    assert_equal @head, sh('git', '-C', @checkout, 'rev-parse', 'HEAD').strip
    assert_equal "two\n", File.read(File.join(@checkout, 'a.txt'))
    assert_equal({ 'dir' => @checkout, 'mode' => 'auto', 'head_sha' => @head, 'head_ref' => 'feature' }, record)
    assert_equal @checkout, GenerateReviewArtifact::State.new(KEY).checkout_dir
  end

  def test_up_again_at_the_same_head_prints_the_same_directory
    up

    assert_equal "#{@checkout}\n", up
    assert_equal 2, sh('git', '-C', @clone, 'worktree', 'list').lines.size
  end

  def test_up_at_another_head_is_refused_until_finish
    up

    error = assert_raises(Refused) { up(sha: @first) }

    assert_match(/already checked out at #{@head}.*run checkout finish first/, error.message)
  end

  def test_up_accepts_a_pull_request_url
    assert_equal "#{@checkout}\n", up('https://github.com/acme/shop/pull/7')
  end

  def test_up_refuses_a_head_the_fetch_did_not_bring
    error = assert_raises(Refused) { up(sha: 'f' * 40) }

    assert_match(%r{is not in .* after fetching pull/7/head}, error.message)
  end

  def test_up_refuses_outside_a_checkout_of_the_repo
    error = assert_raises(Refused) { up(start: @tmp) }

    assert_match(/no git or jj checkout found/, error.message)
  end

  def set_local_dir(dir)
    file = File.join(ENV['XDG_CONFIG_HOME'], 'pr-review-page', 'config.json')
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, JSON.generate('repos' => { 'acme/shop' => { 'local_dir' => dir } }))
  end

  def test_up_from_an_unrelated_directory_uses_the_local_dir
    set_local_dir(@clone)

    assert_equal "#{@checkout}\n", up(start: @tmp)
    assert_equal @head, sh('git', '-C', @checkout, 'rev-parse', 'HEAD').strip
  end

  def test_locate_from_an_unrelated_directory_uses_the_local_dir
    set_local_dir(@clone)

    assert_equal @clone, GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: @tmp).root
  end

  def test_locate_falls_through_from_a_different_repository_to_the_local_dir
    other = File.join(@tmp, 'other')
    sh('git', 'init', '-q', '-b', 'main', other)
    sh('git', '-C', other, 'remote', 'add', 'origin', 'https://github.com/other/thing.git')
    set_local_dir(@clone)

    assert_equal @clone, GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: other).root
  end

  def test_locate_refuses_a_local_dir_that_is_a_checkout_of_another_repository
    sh('git', '-C', @clone, 'remote', 'set-url', 'origin', 'https://github.com/other/thing.git')
    set_local_dir(@clone)

    error = assert_raises(Refused) { GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: @tmp) }

    assert_match(/local_dir #{Regexp.escape(@clone)}: checkout is other\/thing, not acme\/shop/, error.message)
  end

  def test_up_matches_and_fetches_from_the_configured_remote
    sh('git', '-C', @clone, 'remote', 'rename', 'origin', 'upstream')
    sh('git', '-C', @clone, 'remote', 'add', 'origin', 'https://github.com/fork/shop.git')
    file = File.join(ENV['XDG_CONFIG_HOME'], 'pr-review-page', 'config.json')
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, JSON.generate('repos' => { 'acme/shop' => { 'local_dir' => @clone, 'remote' => 'upstream' } }))

    assert_equal "#{@checkout}\n", up(start: @tmp)
    assert_equal @head, sh('git', '-C', @checkout, 'rev-parse', 'HEAD').strip
  end

  def test_locate_names_the_remote_key_when_the_local_dir_is_another_repository
    sh('git', '-C', @clone, 'remote', 'set-url', 'origin', 'https://github.com/fork/shop.git')
    set_local_dir(@clone)

    error = assert_raises(Refused) { GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: @tmp) }

    assert_match(/config set --repo acme\/shop remote <name>/, error.message)
  end

  def test_locate_refuses_a_local_dir_that_is_not_a_checkout
    set_local_dir(@tmp)

    error = assert_raises(Refused) { GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: @tmp) }

    assert_match(/local_dir #{Regexp.escape(@tmp)} is not a git or jj checkout/, error.message)
  end

  def test_locate_names_the_local_dir_key_when_nothing_is_found
    error = assert_raises(Refused) { GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: @tmp) }

    assert_match(/set local_dir: config set --repo acme\/shop local_dir <path>/, error.message)
  end

  def test_finish_removes_the_worktree_and_the_record
    up
    _out, err = finish

    refute File.exist?(@checkout)
    refute File.exist?(File.join(@state.dir, 'checkout.json'))
    assert_equal 1, sh('git', '-C', @clone, 'worktree', 'list').lines.size
    assert_equal '', err
  end

  def test_finish_works_from_another_directory
    up
    finish(start: @tmp)

    refute File.exist?(@checkout)
  end

  def test_finish_without_a_checkout_only_says_so
    _out, err = finish

    assert_equal "no checkout recorded for #{KEY}\n", err
  end

  def test_up_again_after_finish_makes_a_new_worktree
    up
    finish

    assert_equal "#{@checkout}\n", up
    assert File.directory?(@checkout)
  end

  def test_up_recovers_a_worktree_directory_removed_by_hand
    up
    FileUtils.rm_rf(@checkout)

    assert_equal "#{@checkout}\n", up
    assert_equal @head, sh('git', '-C', @checkout, 'rev-parse', 'HEAD').strip
  end

  def test_up_says_when_the_recorded_checkout_is_gone
    up
    FileUtils.rm_rf(@checkout)

    _out, err = capture_io { Checkout.run(['up', KEY], github_for: ->(_repo) { StubGitHub.new(@head) }, start: @clone) }

    assert_match(/checkout missing: #{Regexp.escape(@checkout)} is gone, checking out again/, err)
  end

  def test_command_mode_stops_a_command_that_runs_past_the_timeout
    pids = File.join(@tmp, 'pids')
    command_config(checkout_command: [script('up.sh', "sleep 30 & echo $! > #{pids}; wait")], checkout_timeout: 1)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    error = assert_raises(Refused) { capture_io { up } }

    assert_match(/review.checkout_command timed out after 1 s \(review.checkout_timeout\)/, error.message)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 10
    child = File.read(pids).to_i
    assert_raises(Errno::ESRCH) { Process.kill(0, child) }
    refute File.exist?(File.join(@state.dir, 'checkout.json'))
  end

  def test_command_mode_shows_the_command_stderr_while_it_runs
    target = made_directory
    go = File.join(@tmp, 'go')
    command_config(checkout_command: [script('up.sh', %(printf 'queued behind another checkout' >&2; for i in $(seq 100); do [ -e #{go} ] && echo #{target} && exit 0; sleep 0.1; done; exit 1))])

    out, err = capture_io do
      watcher = Thread.new do
        100.times do
          break FileUtils.touch(go) if $stderr.string.include?('queued')

          sleep 0.05
        end
      end
      Checkout.run(['up', KEY], github_for: ->(_repo) { StubGitHub.new(@head) }, start: @clone)
      watcher.join
    end

    assert_equal "#{target}\n", out
    assert_equal 'queued behind another checkout', err
  end

  def test_up_uses_the_jj_git_store_of_a_non_colocated_repo
    skip 'jj is not installed' unless system('jj', '--version', out: File::NULL, err: File::NULL)
    root = make_jj_repo
    sh('jj', '-R', root, 'git', 'remote', 'add', 'origin', @origin)

    assert_equal "#{@checkout}\n", up(start: root)
    assert_equal @head, sh('git', '-C', @checkout, 'rev-parse', 'HEAD').strip
    finish(start: root)

    refute File.exist?(@checkout)
  end

  def test_command_mode_fills_placeholders_and_takes_the_last_stdout_line
    target = made_directory
    args = File.join(@tmp, 'args')
    command_config(checkout_command: [script('up.sh', %(echo "chatter"; echo "$@" > #{args}; echo #{target}))] + %w[{key} {owner} {repo} {number} {head_ref} {head_sha}])

    out = up

    assert_equal "#{target}\n", out
    assert_equal "acme/shop/7 acme shop 7 feature #{@head}\n", File.read(args)
    assert_equal({ 'dir' => target, 'mode' => 'command', 'head_sha' => @head, 'head_ref' => 'feature' }, record)
  end

  def test_command_mode_up_again_does_not_run_the_command
    target = made_directory
    runs = File.join(@tmp, 'runs')
    command_config(checkout_command: [script('up.sh', %(echo x >> #{runs}; echo #{target}))])
    up
    up

    assert_equal "x\n", File.read(runs)
  end

  def test_command_mode_refuses_without_a_command
    command_config

    assert_match(/review.checkout_command is not set/, assert_raises(Refused) { up }.message)
  end

  def test_command_mode_refuses_a_last_line_that_is_not_a_directory
    command_config(checkout_command: [script('up.sh', 'echo /nonexistent/dir')])

    assert_match(%r{"/nonexistent/dir" as its last line, which is not a directory}, assert_raises(Refused) { up }.message)
  end

  def test_command_mode_refuses_a_failing_command
    command_config(checkout_command: [script('up.sh', 'echo oops >&2; exit 4')])

    assert_match(/review.checkout_command exited 4/, assert_raises(Refused) { capture_io { up } }.message)
  end

  def test_unknown_mode_is_refused
    write_config('checkout' => 'worktrees')

    assert_match(/review.checkout is "worktrees"/, assert_raises(Refused) { up }.message)
  end

  def test_command_mode_finish_runs_the_finish_command_and_forgets_a_removed_directory
    target = made_directory
    seen = File.join(@tmp, 'seen')
    command_config(checkout_command: [script('up.sh', "echo #{target}")],
                   finish_command: [script('finish.sh', %(echo "$@" > #{seen}; rmdir #{target}))] + %w[{dir} {key} {head_sha} {head_ref}])
    up
    finish

    assert_equal "#{target} acme/shop/7 #{@head} feature\n", File.read(seen)
    refute File.exist?(File.join(@state.dir, 'checkout.json'))
  end

  def test_command_mode_finish_keeps_the_record_while_the_directory_exists
    target = made_directory
    command_config(checkout_command: [script('up.sh', "echo #{target}")])
    up

    error = assert_raises(Refused) { finish }

    assert_match(/#{Regexp.escape(target)} still exists: checkout.json kept/, error.message)
    assert_equal target, record['dir']
  end

  def files_and_full_commands(target)
    files = File.join(@tmp, 'files-runs')
    full = File.join(@tmp, 'full-runs')
    command_config(checkout_command: [script('up.sh', %(echo x >> #{full}; echo #{target}))],
                   files_checkout_command: [script('files.sh', %(echo "$@" >> #{files}; echo #{target}))] + %w[{number} {head_sha}])
    [files, full]
  end

  def test_files_only_up_runs_the_files_checkout_command
    target = made_directory
    files, full = files_and_full_commands(target)

    assert_equal "#{target}\n", up(KEY, '--files-only')
    assert_equal "7 #{@head}\n", File.read(files)
    refute File.exist?(full)
    assert_equal({ 'dir' => target, 'mode' => 'command', 'head_sha' => @head, 'head_ref' => 'feature', 'files_only' => true }, record)
  end

  def test_up_after_a_files_only_checkout_runs_the_checkout_command
    target = made_directory
    files, full = files_and_full_commands(target)
    up(KEY, '--files-only')

    assert_equal "#{target}\n", up
    assert_equal "x\n", File.read(full)
    assert_equal 1, File.read(files).lines.size
    refute record.key?('files_only')
  end

  def test_files_only_up_after_a_full_checkout_prints_it_without_running_anything
    target = made_directory
    files, full = files_and_full_commands(target)
    up

    assert_equal "#{target}\n", up(KEY, '--files-only')
    assert_equal "x\n", File.read(full)
    refute File.exist?(files)
  end

  def test_files_only_up_without_a_files_command_makes_a_full_checkout
    target = made_directory
    runs = File.join(@tmp, 'runs')
    command_config(checkout_command: [script('up.sh', %(echo x >> #{runs}; echo #{target}))])
    up(KEY, '--files-only')

    assert_equal "x\n", File.read(runs)
    refute record.key?('files_only')
  end

  def test_files_only_in_auto_mode_is_a_full_worktree
    assert_equal "#{@checkout}\n", up(KEY, '--files-only')
    refute record.key?('files_only')
  end

  def test_verbs_and_arity_are_usage_errors
    assert_raises(Usage) { Checkout.run(['frobnicate', KEY]) }
    assert_raises(Usage) { Checkout.run(['up']) }
    assert_raises(Usage) { Checkout.run(['finish', KEY, 'extra']) }
    assert_raises(Usage) { Checkout.run(['up', KEY, '--fast']) }
    assert_raises(Usage) { Checkout.run(['finish', KEY, '--files-only']) }
  end
end

require_relative 'repro_fixture'

class ReproUploadTest < Minitest::Test
  include ReproFixture

  Refused = GenerateReviewArtifact::Commands::Refused

  def setup
    setup_repro
    @root = make_git_repo
    link_review(@root)
    auto_config
    @site = FakeSite.new
    @site.put_page(KEY, {})
    %w[alpha beta].each { @site.touch(KEY, "findings/#{it}", { 'title' => it }) }
  end

  def teardown
    GenerateReviewArtifact::Registry.repro_publisher = nil
    teardown_repro
  end

  class AutoPublisher
    attr_reader :calls
    attr_accessor :fail_on

    def initialize(state)
      @state = state
      @calls = []
    end

    def preview(number, id)
      @calls << [:preview, number, id]
      raise GenerateReviewArtifact::ReproPublisherError, 'checks failed' if id == fail_on

      { 'sha' => 'a' * 40 }
    end

    def publish(number, id, sha)
      @calls << [:publish, number, id, sha]
      record = GenerateReviewArtifact::ReproStore.load_record(@state, id)
      record.merge('published' => [{ 'sha' => sha, 'branch' => "tester/repro/#{number}/#{id}-1", 'subject' => record['subject'] }])
    end
  end

  def auto_publisher
    @publisher = AutoPublisher.new(@state)
    GenerateReviewArtifact::Registry.repro_publisher = @publisher
  end

  def enable_auto(on = true) = auto_config('publish' => { 'auto' => on })

  def titled_run(id = 'alpha', title: 'Show the total is off')
    new_repro(id, extra: title ? ['--title', title] : [])
    rcommand('run', KEY, id, '--on', @shas[1])
  end

  def stored(id)
    doc = @site.doc(KEY, 'reproduction', "#{id}-runner")
    doc&.merge('data' => GenerateReviewArtifact::Reproduction.runner_record(doc['data']))
  end

  def test_upload_writes_each_record_to_the_site_and_prints_the_link
    new_repro
    rcommand('run', KEY, 'alpha', '--on', @shas[1])
    rcommand('skip', KEY, 'beta', '--reason', 'needs production data')

    out = rcommand('upload', KEY)

    assert_equal "reproduction/alpha-runner: reproduced (introduced, unit)\nreproduction/beta-runner: not_attempted (needs production data)\nhttps://pages.fake/r/#{KEY}/\n", out
    assert_equal 'reproduced', stored('alpha')['data']['verdict']
    assert_equal %w[head parent subject], stored('alpha')['data']['run_files'].keys.sort
    assert_equal 'needs production data', stored('beta')['data']['reason']
  end

  def test_upload_embeds_run_files_that_link_to_the_repository
    new_repro
    rcommand('run', KEY, 'alpha', '--on', @shas[1])
    rcommand('upload', KEY)

    file = stored('alpha')['data']['run_files']['subject']

    assert_includes file, "https://github.com/acme/shop/commit/#{@shas[1]}"
    assert_includes file, '$ bin/test spec/alpha_spec.rb'
    assert_includes file, '# 🔴 Failed · affected commit'
  end

  def test_upload_overwrites_an_existing_doc_using_its_version
    rcommand('skip', KEY, 'alpha', '--reason', 'first')
    rcommand('upload', KEY)
    rcommand('skip', KEY, 'alpha', '--reason', 'second')
    rcommand('upload', KEY)

    assert_equal ['second', 2], [stored('alpha')['data']['reason'], stored('alpha')['version']]
  end

  def test_upload_retries_when_the_doc_changes_underneath
    rcommand('skip', KEY, 'alpha', '--reason', 'mine')
    @site.before_write = -> { @site.touch(KEY, 'reproduction/alpha-runner', { 'name' => 'runner', 'verdict' => 'not_attempted', 'reason' => 'theirs' }) }

    rcommand('upload', KEY)

    assert_equal 'mine', stored('alpha')['data']['reason']
    assert_equal 2, @site.writes.size
  end

  def test_upload_writes_a_general_reproduction_and_deletes_the_old_repro_doc
    @site.touch(KEY, 'repro/alpha', { 'verdict' => 'not_attempted', 'reason' => 'old' })
    new_repro
    rcommand('run', KEY, 'alpha', '--on', @shas[1])

    rcommand('upload', KEY)

    data = @site.doc(KEY, 'reproduction', 'alpha-runner')['data']
    assert_empty GenerateReviewArtifact::Reproduction.entry_problems(data, 'alpha')
    assert_equal %w[alpha runner reproduced], data.values_at('finding', 'name', 'verdict')
    assert_nil @site.doc(KEY, 'repro', 'alpha')
  end

  def test_upload_puts_the_fix_re_runs_in_the_fix_map_and_keeps_earlier_ones
    @site.touch(KEY, 'reproduction/alpha-runner', { 'name' => 'runner', 'finding' => 'alpha', 'fix' => { 'e' * 40 => { 'result' => 'not_fixed' } } })
    rcommand('skip', KEY, 'alpha', '--reason', 'x')
    File.write(File.join(@state.dir, 'repro', 'alpha', 'fix.json').tap { FileUtils.mkdir_p(File.dirname(it)) },
               JSON.generate('checks' => { 'f' * 40 => { 'result' => 'fixed', 'at' => '2026-12-08T10:00:00Z' } }))

    rcommand('upload', KEY)

    assert_equal({ 'e' * 40 => { 'result' => 'not_fixed' }, 'f' * 40 => { 'result' => 'fixed', 'at' => '2026-12-08T10:00:00Z' } },
                 @site.doc(KEY, 'reproduction', 'alpha-runner')['data']['fix'])
  end

  def test_upload_refuses_every_record_for_a_finding_the_page_lacks
    rcommand('skip', KEY, 'gamma', '--reason', 'x')

    assert_equal 'gamma: no such finding on acme/shop/7', assert_raises(Refused) { rcommand('upload', KEY) }.message
    assert_empty @site.writes
  end

  def test_upload_refuses_invalid_records
    FileUtils.mkdir_p(File.join(@state.dir, 'repro'))
    File.write(File.join(@state.dir, 'repro', 'alpha.json'), JSON.generate('finding' => 'alpha', 'verdict' => 'not_attempted', 'reason' => ' '))
    File.write(File.join(@state.dir, 'repro', 'beta.json'), JSON.generate('finding' => 'beta', 'verdict' => 'reproduced', 'qualifier' => 'x', 'level' => 'big', 'runs' => []))

    message = assert_raises(Refused) { rcommand('upload', KEY) }.message

    assert_includes message, 'alpha: reason is required for not_attempted'
    assert_includes message, 'beta: qualifier "x" not in introduced|pre_existing|unknown'
    assert_includes message, 'beta: level "big" not in request|system|unit'
    assert_includes message, 'beta: spec_text is required'
    assert_includes message, 'beta: runs must be an object with a subject or x run'
  end

  def test_upload_without_records_is_refused
    assert_match(/no repro records/, assert_raises(Refused) { rcommand('upload', KEY) }.message)
  end

  def test_upload_does_not_publish_when_auto_is_off
    auto_publisher
    titled_run

    rcommand('upload', KEY)

    assert_empty @publisher.calls
  end

  def test_upload_publishes_a_reproduced_record_and_sends_the_published_entry
    enable_auto
    auto_publisher
    titled_run

    out = rcommand('upload', KEY)

    assert_equal [[:preview, '7', 'alpha'], [:publish, '7', 'alpha', 'a' * 40]], @publisher.calls
    assert_includes out, "repro/alpha: published tester/repro/7/alpha-1 #{'a' * 10}\n"
    assert_equal ['tester/repro/7/alpha-1'], stored('alpha')['data']['published'].map { it['branch'] }
  end

  def test_upload_does_not_publish_a_record_already_published_for_its_subject
    enable_auto
    auto_publisher
    titled_run
    path = File.join(@state.dir, 'repro', 'alpha.json')
    data = JSON.parse(File.read(path))
    File.write(path, JSON.generate(data.merge('published' => [{ 'sha' => 'b' * 40, 'subject' => data['subject'] }])))

    rcommand('upload', KEY)

    assert_empty @publisher.calls
  end

  def test_upload_publishes_again_when_the_spec_changed_since_it_was_published
    enable_auto
    auto_publisher
    titled_run
    path = File.join(@state.dir, 'repro', 'alpha.json')
    data = JSON.parse(File.read(path))
    old = { 'sha' => 'b' * 40, 'subject' => data['subject'], 'spec_digest' => Digest::SHA256.hexdigest('another spec') }
    File.write(path, JSON.generate(data.merge('published' => [old])))

    rcommand('upload', KEY)

    assert_equal [:preview, :publish], @publisher.calls.map(&:first)
  end

  def test_rewriting_a_record_keeps_what_was_published
    titled_run
    path = File.join(@state.dir, 'repro', 'alpha.json')
    data = JSON.parse(File.read(path))
    entry = { 'sha' => 'b' * 40, 'subject' => data['subject'], 'branch' => 'tester/repro/7/alpha-1' }
    File.write(path, JSON.generate(data.merge('published' => [entry])))

    GenerateReviewArtifact::ReproStore.write_record(@state, 'alpha', data.reject { |key, _| key == 'published' })

    assert_equal [entry], JSON.parse(File.read(path))['published']
  end

  def test_upload_does_not_publish_a_record_that_did_not_reproduce
    enable_auto
    auto_publisher
    titled_run
    path = File.join(@state.dir, 'repro', 'alpha.json')
    File.write(path, JSON.generate(JSON.parse(File.read(path)).merge('verdict' => 'not_reproduced')))

    rcommand('upload', KEY)

    assert_empty @publisher.calls
  end

  def test_upload_does_not_publish_a_removal_record_without_shown_sensitivity
    enable_auto
    auto_publisher
    titled_run
    path = File.join(@state.dir, 'repro', 'alpha.json')
    File.write(path, JSON.generate(JSON.parse(File.read(path)).merge('mode_kind' => 'removal', 'sensitivity' => 'not_shown')))

    rcommand('upload', KEY)

    assert_empty @publisher.calls
  end

  def test_upload_titles_an_untitled_record_with_the_finding_subject
    enable_auto
    auto_publisher
    titled_run(title: nil)
    @site.touch(KEY, 'findings/alpha', { 'title' => 'alpha', 'subject' => 'Total ignores the discount' })

    rcommand('upload', KEY)

    assert_equal 'Total ignores the discount', GenerateReviewArtifact::ReproStore.meta(@state, 'alpha')['title']
    assert_equal 2, @publisher.calls.size
  end

  def test_upload_leaves_an_untitled_record_unpublished_when_the_subject_is_too_long
    enable_auto
    auto_publisher
    titled_run(title: nil)
    @site.touch(KEY, 'findings/alpha', { 'title' => 'alpha', 'subject' => 'x' * 73 })

    error = assert_raises(Refused) { rcommand('upload', KEY) }

    assert_includes error.message, 'repro/alpha: not published: no title'
    assert_empty @publisher.calls
    assert stored('alpha')
  end

  def test_upload_uploads_every_record_then_refuses_naming_the_one_that_failed_to_publish
    enable_auto
    auto_publisher
    titled_run('alpha')
    titled_run('beta')
    @publisher.fail_on = 'alpha'

    error = assert_raises(Refused) { rcommand('upload', KEY) }

    assert_equal 'repro/alpha: not published: checks failed', error.message
    assert_nil stored('alpha')['data']['published']
    assert_equal ['tester/repro/7/beta-1'], stored('beta')['data']['published'].map { it['branch'] }
  end

  def force_push(c2_title: 'c2', extra: [], c2_lib: "v2\n")
    sh('git', '-C', @root, 'checkout', '-q', '-b', 'rewritten', @shas[0])
    commit = lambda do |files, message|
      put(@root, files)
      sh('git', '-C', @root, 'add', '-A')
      sh('git', '-C', @root, 'commit', '-q', '-m', message)
      sh('git', '-C', @root, 'rev-parse', 'HEAD').strip
    end
    new_c2 = commit.call({ 'lib.txt' => c2_lib, 'note.txt' => "n\n" }, c2_title)
    new_c3 = commit.call({ 'other.txt' => "o\n" }, 'c3')
    commits = [{ 'sha' => new_c2, 'title' => c2_title, 'author' => 'dev' }, { 'sha' => new_c3, 'title' => 'c3', 'author' => 'dev' }] + extra
    rewritten = [{ 'sha' => @shas[1], 'title' => 'c2', 'author' => 'dev' }, { 'sha' => @shas[2], 'title' => 'c3', 'author' => 'dev' }]
    data = { 'pr' => { 'head_sha' => new_c3, 'merge_base' => @shas[0] }, 'commits' => commits, 'rewritten_commits' => rewritten }
    File.write(File.join(@state.dir, 'build', 'review-data.json'), JSON.generate(data))
    new_c2
  end

  def test_upload_reruns_a_force_pushed_record_on_the_commit_with_the_same_title_and_author_then_publishes_it
    enable_auto
    auto_publisher
    titled_run
    new_c2 = force_push

    out = rcommand('upload', KEY)

    assert_includes out, "repro/alpha: #{@shas[1][0, 10]} is gone from the PR; re-ran on #{new_c2[0, 10]}: reproduced\n"
    assert_equal new_c2, record['subject']
    assert_equal [[:preview, '7', 'alpha'], [:publish, '7', 'alpha', 'a' * 40]], @publisher.calls
  end

  def test_upload_keeps_the_earlier_published_entries_when_it_reruns_a_force_pushed_record
    enable_auto
    auto_publisher
    titled_run
    path = File.join(@state.dir, 'repro', 'alpha.json')
    old = JSON.parse(File.read(path)).merge('published' => [{ 'sha' => 'b' * 40, 'subject' => 'c' * 40 }])
    File.write(path, JSON.generate(old))
    force_push

    rcommand('upload', KEY)

    assert_equal [{ 'sha' => 'b' * 40, 'subject' => 'c' * 40 }], record['published']
  end

  def test_upload_keeps_a_force_pushed_record_that_no_longer_reproduces_and_stores_a_fix_check
    enable_auto
    auto_publisher
    titled_run
    before = File.binread(File.join(@state.dir, 'repro', 'alpha.json'))
    new_c2 = force_push(c2_lib: "v1\n")

    out = rcommand('upload', KEY)
    fix = GenerateReviewArtifact::ReproStore.load_fix(@state, 'alpha')

    assert_includes out, "repro/alpha: no longer reproduces at #{new_c2[0, 10]}; see the fix check\n"
    refute_includes out, 're-ran on'
    assert_equal before, File.binread(File.join(@state.dir, 'repro', 'alpha.json'))
    assert_equal 'reproduced', stored('alpha')['data']['verdict']
    assert_equal @shas[1], stored('alpha')['data']['subject']
    assert_equal [new_c2], fix['checks'].keys
    assert_equal ['fixed', @shas[1]], [fix['checks'][new_c2]['result'], fix['was']['sha']]
    assert_empty @publisher.calls
  end

  def test_upload_a_force_pushed_record_that_still_reproduces_is_replaced_and_published_as_before
    enable_auto
    auto_publisher
    titled_run
    new_c2 = force_push

    rcommand('upload', KEY)

    assert_equal new_c2, stored('alpha')['data']['subject']
    assert_nil GenerateReviewArtifact::ReproStore.load_fix(@state, 'alpha')
    assert_equal 2, @publisher.calls.size
    runs = JSON.parse(File.read(File.join(@state.dir, 'repro', 'alpha.json')))['runs'].values.compact.map { it['json'] }.compact
    refute_empty runs
    assert(runs.all? { it.start_with?(File.join(@state.dir, 'repro', 'alpha', 'runs', '')) && File.file?(it) })
    refute File.exist?(File.join(@state.dir, 'repro', 'alpha', 'fix-runs', new_c2))
  end

  def test_upload_refuses_a_force_pushed_record_with_no_commit_of_the_same_title
    enable_auto
    auto_publisher
    titled_run
    force_push(c2_title: 'c2 reworded')

    error = assert_raises(Refused) { rcommand('upload', KEY) }

    assert_includes error.message, "repro/alpha: not published: #{@shas[1][0, 10]} was rewritten and no commit on the PR has its title \"c2\""
    assert_equal @shas[1], record['subject']
    assert_empty @publisher.calls
  end

  def test_upload_refuses_a_force_pushed_record_when_two_commits_share_the_title_and_author
    enable_auto
    auto_publisher
    titled_run
    force_push(extra: [{ 'sha' => 'd' * 40, 'title' => 'c2', 'author' => 'dev' }])

    error = assert_raises(Refused) { rcommand('upload', KEY) }

    assert_includes error.message, 'was rewritten and 2 commits'
    assert_empty @publisher.calls
  end

  def drop_rewritten_commits
    file = File.join(@state.dir, 'build', 'review-data.json')
    File.write(file, JSON.generate(JSON.parse(File.read(file)).merge('rewritten_commits' => [])))
  end

  def test_upload_maps_a_force_pushed_subject_through_its_local_commit_when_the_page_dropped_it
    enable_auto
    auto_publisher
    titled_run
    new_c2 = force_push
    drop_rewritten_commits

    out = rcommand('upload', KEY)

    assert_includes out, "repro/alpha: #{@shas[1][0, 10]} is gone from the PR; re-ran on #{new_c2[0, 10]}: reproduced\n"
    assert_equal new_c2, record['subject']
  end

  def test_upload_refuses_a_dropped_subject_whose_local_title_matches_no_commit
    enable_auto
    auto_publisher
    titled_run
    force_push(c2_title: 'c2 reworded')
    drop_rewritten_commits

    error = assert_raises(Refused) { rcommand('upload', KEY) }

    assert_includes error.message, "#{@shas[1][0, 10]} was rewritten and no commit on the PR has its local title \"c2\""
    assert_empty @publisher.calls
  end

  def test_upload_refuses_a_force_pushed_subject_that_is_nowhere_to_be_found
    enable_auto
    auto_publisher
    titled_run
    force_push
    drop_rewritten_commits
    path = File.join(@state.dir, 'repro', 'alpha.json')
    File.write(path, JSON.generate(JSON.parse(File.read(path)).merge('subject' => 'e' * 40)))

    error = assert_raises(Refused) { rcommand('upload', KEY) }

    assert_includes error.message, "eeeeeeeeee is not in the PR's commits, its rewritten commits or the local repository"
    assert_empty @publisher.calls
  end

  def test_upload_does_not_rerun_a_record_whose_subject_is_still_on_the_pr
    enable_auto
    auto_publisher
    titled_run
    before = record['at']

    out = rcommand('upload', KEY)

    refute_includes out, 're-ran on'
    assert_equal before, record['at']
  end

  def run_file(record, label, **) = GenerateReviewArtifact::RunFile.new(record, label, **).to_s

  def base_record(extra = {})
    { 'spec_paths' => ['spec/a_spec.rb'], 'spec_text' => "line one\nline two\n", 'runs' => { 'subject' => { 'status' => 'failed', 'commit' => 'a' * 40 } },
      'expect' => { 'subject' => 'fail' } }.merge(extra)
  end

  def test_run_file_without_a_display_command_has_no_console_blocks
    rspec = File.join(@tmp, 'r.json')
    File.write(rspec, JSON.generate('examples' => [{ 'full_description' => 'works', 'status' => 'passed' }], 'summary' => { 'duration' => 1.5 }, 'summary_line' => '1 example'))
    record = base_record('runs' => { 'subject' => { 'status' => 'passed', 'commit' => 'a' * 40, 'json' => rspec } })

    text = run_file(record, 'subject')

    refute_includes text, 'console'
    assert_includes text, '+ works'
    assert_includes text, '| Result | 1 example · 1.5 s |'
  end

  def test_run_file_with_a_display_command_ends_in_the_summary_console_block
    rspec = File.join(@tmp, 'r.json')
    File.write(rspec, JSON.generate('examples' => [], 'summary' => { 'duration' => 1.5 }, 'summary_line' => '0 examples'))
    record = base_record('display_command' => 'make test T=spec/a_spec.rb', 'runs' => { 'subject' => { 'status' => 'failed', 'commit' => 'a' * 40, 'json' => rspec } })

    assert_includes run_file(record, 'subject'), "```console\n$ make test T=spec/a_spec.rb\n0 examples\nFinished in 1.5 seconds\n```"
  end

  def test_run_file_removal_sections
    record = base_record('mode_kind' => 'removal', 'display_command' => 'make test', 'removal' => { 'patch' => "-a\n+b\n", 'paths' => %w[x.rb y.rb] },
                         'breaks' => { 'title' => 'Break it', 'patch' => "-c\n+d\n" },
                         'runs' => { 'subject' => { 'status' => 'passed', 'commit' => 'a' * 40 }, 'unchanged' => { 'status' => 'passed', 'commit' => 'a' * 40 },
                                     'sensitive' => { 'status' => 'failed', 'commit' => 'a' * 40 } }, 'expect' => { 'subject' => 'pass', 'unchanged' => 'pass', 'sensitive' => 'fail' })

    assert_includes run_file(record, 'subject'), "## What was removed\n\n```diff\n-a\n+b\n```"
    assert_includes run_file(record, 'unchanged'), "$ git checkout HEAD~2 -- x.rb y.rb\n$ make test\n"
    assert_includes run_file(record, 'sensitive'), "## What was also removed\n\nBreak it"
  end

  def test_run_file_removal_as_it_is_section_needs_a_display_command
    record = base_record('mode_kind' => 'removal', 'removal' => { 'paths' => %w[x.rb] }, 'runs' => { 'unchanged' => { 'status' => 'passed', 'commit' => 'a' * 40 } })

    refute_includes run_file(record, 'unchanged'), 'Run it with the code in place'
  end

  def test_run_file_failure_section_quotes_the_failing_spec_line
    rspec = File.join(@tmp, 'f.json')
    exception = { 'class' => 'X', 'message' => "expected 1\ngot 2", 'backtrace' => ['./spec/a_spec.rb:2:in block', '/gems/x.rb:1'] }
    File.write(rspec, JSON.generate('examples' => [{ 'full_description' => 'fails', 'status' => 'failed', 'exception' => exception }], 'summary' => { 'duration' => 0.2 }, 'summary_line' => '1 example, 1 failure'))
    record = base_record('runs' => { 'subject' => { 'status' => 'failed', 'commit' => 'a' * 40, 'json' => rspec } })

    text = run_file(record, 'subject', repo_url: 'https://github.com/acme/shop')

    assert_includes text, "Failed at [`a_spec.rb:2`](../spec/a_spec.rb#L2):\n\n```ruby\nline two\n```"
    assert_includes text, "```diff\n- expected 1\n- got 2\n```"
    assert_includes text, '| Expected | fail · matched |'
  end

  def test_site_record_returns_records_without_runs_unchanged
    skipped = { 'finding' => 'a', 'verdict' => 'not_attempted', 'reason' => 'r' }

    assert_equal skipped, GenerateReviewArtifact::RunFile.site_record(skipped)
  end
end

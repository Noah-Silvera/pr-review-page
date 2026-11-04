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

  def teardown = teardown_repro

  def stored(id) = @site.doc(KEY, 'repro', id)

  def test_upload_writes_each_record_to_the_site_and_prints_the_link
    new_repro
    rcommand('run', KEY, 'alpha', '--on', @shas[1])
    rcommand('skip', KEY, 'beta', '--reason', 'needs production data')

    out = rcommand('upload', KEY)

    assert_equal "repro/alpha: reproduced (introduced, unit)\nrepro/beta: not_attempted (needs production data)\nhttps://pages.fake/r/#{KEY}/\n", out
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
    @site.before_write = -> { @site.touch(KEY, 'repro/alpha', { 'verdict' => 'not_attempted', 'reason' => 'theirs' }) }

    rcommand('upload', KEY)

    assert_equal 'mine', stored('alpha')['data']['reason']
    assert_equal 2, @site.writes.size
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

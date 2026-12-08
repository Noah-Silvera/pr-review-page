require 'digest'
require_relative 'repro_fixture'

class ReproRunTest < Minitest::Test
  include ReproFixture

  Refused = GenerateReviewArtifact::Commands::Refused
  Usage = GenerateReviewArtifact::ReproUsage

  def setup
    setup_repro
    @root = make_git_repo
    link_review(@root)
    auto_config
  end

  def teardown = teardown_repro

  def run_on(*args, id: 'alpha') = rcommand('run', KEY, id, *args)

  def statuses(rec) = rec['runs'].except('x').transform_values { it && it['status'] }

  def test_change_mode_runs_subject_parent_and_head
    new_repro
    out = run_on('--on', @shas[1])

    assert_equal 0, @exit
    assert_equal({ 'subject' => 'failed', 'parent' => 'passed', 'head' => 'failed' }, statuses(record))
    assert_equal %w[reproduced held changed].first(1), record.values_at('verdict')
    assert_equal ['held', 'same', 'introduced'], record.values_at('control', 'head_state', 'qualifier')
    assert_equal "alpha: reproduced (introduced, unit) record #{File.join(@state.dir, 'repro', 'alpha.json')}\nalpha: write manual steps on the review app: review-page findings edit #{KEY} alpha --steps-file <file>\n", out
    assert_equal({ 'subject' => 'fail', 'parent' => 'any' }, record['expect'])
  end

  def test_record_keeps_every_documented_key
    new_repro
    run_on('--on', @shas[1])
    rec = record

    assert_equal %w[at base change_id commit_id commit_x control display_command expect finding head_state level on pr pr_head qualifier runner runs spec_paths spec_text subject verdict], rec.keys.sort
    assert_equal [7, @shas[2], @shas[1], @shas[1], nil, nil, nil], rec.values_at('pr', 'pr_head', 'subject', 'commit_x', 'base', 'change_id', 'commit_id')
    assert_equal [['spec/alpha_spec.rb'], "want lib.txt=v1\n", 'unit', 'bin/test spec/alpha_spec.rb', 'auto'], rec.values_at('spec_paths', 'spec_text', 'level', 'display_command', 'runner')
    assert_equal rec['runs']['subject'], rec['runs']['x']
  end

  def test_first_mode_uses_the_first_review_commit
    new_repro
    run_on('--on', 'first')

    assert_equal @shas[1], record['subject']
    assert_equal({ 'subject' => 'failed', 'parent' => 'passed', 'head' => 'failed' }, statuses(record))
  end

  def test_change_mode_for_the_head_has_no_head_run
    new_repro
    run_on('--on', @shas[2])

    assert_equal({ 'subject' => 'failed', 'parent' => 'failed', 'head' => nil }, statuses(record))
    assert_equal 'pre_existing', record['qualifier']
  end

  def test_head_mode_runs_head_then_base_expecting_base_to_pass
    new_repro
    run_on('--on', 'head')

    assert_equal({ 'subject' => 'failed', 'base' => 'passed' }, statuses(record))
    assert_equal({ 'subject' => 'fail', 'base' => 'pass' }, record['expect'])
    assert_equal [@shas[2], @shas[0], 'held', nil], record.values_at('subject', 'base', 'control', 'head_state')
  end

  def test_base_mode_runs_base_then_head_with_no_control_by_default
    new_repro
    run_on('--on', 'base')

    assert_equal({ 'subject' => 'passed', 'head' => 'failed' }, statuses(record))
    assert_equal({ 'subject' => 'fail' }, record['expect'])
    assert_equal %w[not_reproduced none changed], record.values_at('verdict', 'control', 'head_state')
  end

  def test_explicit_head_and_base_override_the_review_data
    new_repro
    run_on('--on', 'head', '--head', @shas[1], '--base', @shas[0])

    assert_equal [@shas[1], @shas[0]], record.values_at('subject', 'base')
  end

  def test_base_equal_to_head_is_refused
    new_repro

    error = assert_raises(Refused) { run_on('--on', 'head', '--base', @shas[2]) }
    assert_match(/same commit/, error.message)
  end

  def test_head_defaults_need_a_build_or_an_explicit_head
    new_repro
    File.delete(File.join(@state.dir, 'build', 'review-data.json'))

    assert_raises(Refused) { run_on('--on', @shas[1]) }
    run_on('--on', @shas[1], '--head', @shas[2])

    assert_equal @shas[2], record['pr_head']
  end

  def test_expect_overrides_a_default
    new_repro
    run_on('--on', @shas[1], '--expect', 'parent=pass')

    assert_equal({ 'subject' => 'fail', 'parent' => 'pass' }, record['expect'])
  end

  def test_expect_usage_errors
    new_repro
    {
      ['--on', @shas[1], '--expect', 'base=pass'] => /makes no 'base' run/,
      ['--on', @shas[1], '--expect', 'subject=any'] => /not any/,
      ['--on', @shas[1], '--expect', 'parent=maybe'] => /--expect takes/,
      ['--on', 'head', '--expect', 'parent=pass'] => /makes no 'parent' run/,
      ['--on', @shas[1], '--without', '--expect', 'parent=pass'] => /makes no 'parent' run/,
      ['--on', 'base', '--without'] => /makes no run on --on base/,
      [] => /needs --on/
    }.each do |args, pattern|
      error = assert_raises(Usage, args.inspect) { run_on(*args) }
      assert_match(pattern, error.message)
    end
  end

  def test_a_subject_that_errors_is_could_not_check_with_exit_three
    new_repro('alpha', spec: "boom\n")
    out = run_on('--on', @shas[1])

    assert_equal 3, @exit
    assert_match(/alpha: could_not_check/, out)
    refute_match(/manual steps/, out)
    assert_equal 'unexpected exception class: RuntimeError', record['runs']['subject']['reason']
  end

  def test_not_reproduced_still_exits_zero
    new_repro('alpha', spec: "want lib.txt=v2\n")
    run_on('--on', @shas[1])

    assert_equal 0, @exit
    assert_equal 'not_reproduced', record['verdict']
  end

  def test_level_follows_the_spec_path_with_the_rspec_classifier
    { 'spec/requests/a_spec.rb' => 'request', 'spec/system/a_spec.rb' => 'system', 'spec/models/a_spec.rb' => 'unit' }.each do |path, level|
      new_repro(level, spec_path: path)
      run_on('--on', @shas[1], id: level)

      assert_equal level, record(level)['level']
    end
  end

  def test_level_is_unit_with_the_exit_code_classifier
    auto_config('classifier' => 'exit_code')
    new_repro('alpha', spec_path: 'spec/requests/a_spec.rb')
    run_on('--on', @shas[1])

    assert_equal ['unit', 'failed', 0], [record['level'], record['runs']['subject']['status'], record['runs']['subject']['examples']]
  end

  def test_a_reproduction_with_its_own_command_runs_it_in_place_of_the_test_command
    auto_config('classifier' => 'exit_code')
    script = "exit(File.read('lib.txt').strip == 'v1' ? 0 : 1)\n"
    rcommand('new', KEY, 'alpha', '--path', 'script/probe.rb', '--file', spec_file(script), '--command', JSON.generate([RbConfig.ruby, '{path}']))
    run_on('--on', @shas[1])

    assert_equal({ 'subject' => 'failed', 'parent' => 'passed', 'head' => 'failed' }, statuses(record))
    assert_equal ['reproduced', "#{RbConfig.ruby} script/probe.rb"], record.values_at('verdict', 'display_command')
  end

  def test_a_reproduction_command_needs_the_auto_runner_and_a_report_for_junit
    rcommand('new', KEY, 'alpha', '--path', 'script/probe.sh', '--file', spec_file("exit 0\n"), '--command', '["sh", "{path}"]')
    auto_config('classifier' => 'junit', 'test_command' => ['sh', '{path}', '{report}'])

    assert_match(/has no \{report\}/, assert_raises(Refused) { run_on('--on', @shas[1]) }.message)
    repo_config('runner' => 'command', 'classifier' => 'exit_code', 'command' => ['sh', '-c', 'exit 0'])
    assert_match(/only repro.runner auto runs/, assert_raises(Refused) { run_on('--on', @shas[1]) }.message)
  end

  def test_run_outputs_are_kept_and_replaced_per_run
    new_repro
    run_on('--on', @shas[1])
    runs = File.join(@state.dir, 'repro', 'alpha', 'runs')

    assert_equal %w[head.json head.log parent.json parent.log subject.json subject.log], Dir.children(runs).sort
    assert_equal File.join(runs, 'subject.json'), record['runs']['subject']['json']
    run_on('--on', 'head')

    assert_equal %w[base.json base.log subject.json subject.log], Dir.children(runs).sort
    refute_includes Dir.children(File.join(@state.dir, 'repro')), '.alpha.work'
    assert_empty Dir.children(File.join(@state.dir, 'repro')).grep(/\A\.alpha/)
  end

  def test_the_tail_holds_the_last_lines_of_output
    new_repro
    run_on('--on', @shas[1])

    assert_equal "failed: want lib.txt=v1\n", record['runs']['subject']['tail']
  end

  def test_the_users_checkout_is_not_touched_and_no_worktree_is_left
    new_repro('alpha', spec: "write marker.txt\nwant lib.txt=v1\n")
    before = [sh('git', '-C', @root, 'status', '--porcelain=v1', '--untracked-files=all'), sh('git', '-C', @root, 'worktree', 'list')]
    run_on('--on', @shas[1])

    assert_equal before, [sh('git', '-C', @root, 'status', '--porcelain=v1', '--untracked-files=all'), sh('git', '-C', @root, 'worktree', 'list')]
    refute File.exist?(File.join(@root, 'marker.txt'))
  end

  def test_the_spec_is_written_at_its_path_in_the_temporary_checkout
    new_repro('alpha', spec: "want spec/deep/alpha_spec.rb=x\n", spec_path: 'spec/deep/alpha_spec.rb')
    File.write(File.join(@state.dir, 'repro', 'alpha', 'spec.rb'), "want fake_test.rb=nope\n")
    run_on('--on', @shas[1])

    assert_equal 'failed', record['runs']['subject']['status']
  end

  def test_the_test_command_receives_a_repo_relative_spec_path_and_an_absolute_json_out
    new_repro
    auto_config('test_command' => [RbConfig.ruby, '-e', 'File.write(ARGV[2], ARGV.inspect); exit 0', 'x', '{spec_path}', File.join(@tmp, 'args.txt')])
    run_on('--on', @shas[1])

    assert_equal ['x', 'spec/alpha_spec.rb', File.join(@tmp, 'args.txt')].inspect, File.read(File.join(@tmp, 'args.txt'))
  end

  def test_a_timeout_is_an_error_run_and_kills_the_process_group
    new_repro('alpha', spec: "sleep 30\n")
    auto_config('timeout' => 1)
    started = Time.now
    run_on('--on', @shas[1])

    assert_operator Time.now - started, :<, 15
    assert_equal 'timed out after 1s', record['runs']['subject']['reason']
    assert_equal 'error', record['runs']['subject']['status']
    assert_equal 3, @exit
  end

  def test_setup_commands_run_in_the_checkout_before_the_test
    new_repro('alpha', spec: "want prepared.txt=ready\n")
    auto_config('setup' => [[RbConfig.ruby, '-e', "File.write('prepared.txt', 'ready')"]])
    run_on('--on', @shas[1])

    assert_equal 'passed', record['runs']['subject']['status']
  end

  def test_a_failing_setup_command_is_an_error_run
    new_repro
    auto_config('setup' => [[RbConfig.ruby, '-e', 'exit 4']])
    run_on('--on', @shas[1])

    assert_match(/setup failed: .*ruby.* \(exit 4\)/, record['runs']['subject']['reason'])
  end

  def test_a_missing_executable_is_an_error_run
    new_repro
    auto_config('test_command' => ['/nonexistent/runner'])
    run_on('--on', @shas[1])

    assert_match(/could not start \/nonexistent\/runner/, record['runs']['subject']['reason'])
  end

  def test_runner_none_refuses_every_run
    new_repro
    auto_config('runner' => 'none')

    error = assert_raises(Refused) { run_on('--on', @shas[1]) }
    assert_equal 'reproductions are not set up for acme/shop: see config show --repo acme/shop', error.message
  end

  def test_missing_test_command_is_refused
    new_repro
    auto_config('test_command' => nil)
    File.write(File.join(ENV['XDG_CONFIG_HOME'], 'pr-review-page', 'config.json'), JSON.generate('repos' => { 'acme/shop' => { 'repro' => { 'runner' => 'auto' } } }))

    assert_match(/repro.test_command is not set/, assert_raises(Refused) { run_on('--on', @shas[1]) }.message)
  end

  def test_unknown_finding_is_refused
    assert_raises(Refused) { run_on('--on', @shas[1], id: 'ghost') }
  end

  def test_a_checkout_for_another_repository_is_refused
    FileUtils.rm_rf(@root)
    @root = make_git_repo(origin: 'https://github.com/other/thing.git')
    link_review(@root)
    new_repro

    assert_match(/other\/thing/, assert_raises(Refused) { run_on('--on', @shas[1]) }.message)
  end

  def test_a_run_without_a_checkout_is_refused_and_records_nothing
    File.delete(File.join(@state.dir, 'checkout.json'))
    new_repro
    error = assert_raises(Refused) { Dir.chdir(@root) { run_on('--on', @shas[1]) } }

    assert_equal "no checkout for #{KEY}: run review-page checkout up #{KEY} first", error.message
    refute File.exist?(File.join(@state.dir, 'repro', 'alpha.json'))
  end

  def test_a_run_whose_checkout_is_gone_is_refused_and_records_nothing
    gone = File.join(@tmp, 'gone')
    File.write(File.join(@state.dir, 'checkout.json'), JSON.generate('dir' => gone))
    new_repro
    error = assert_raises(Refused) { Dir.chdir(@root) { run_on('--on', @shas[1]) } }

    assert_equal "the checkout for #{KEY} at #{gone} is gone: run review-page checkout up #{KEY}", error.message
    refute File.exist?(File.join(@state.dir, 'repro', 'alpha.json'))
  end

  def test_a_run_on_a_files_only_checkout_is_refused_and_records_nothing
    File.write(File.join(@state.dir, 'checkout.json'), JSON.generate('dir' => @root, 'files_only' => true))
    new_repro
    error = assert_raises(Refused) { Dir.chdir(@root) { run_on('--on', @shas[1]) } }

    assert_equal "the checkout for #{KEY} has files only: run review-page checkout up #{KEY}", error.message
    refute File.exist?(File.join(@state.dir, 'repro', 'alpha.json'))
  end

  def test_the_command_runner_exit_three_quotes_the_runner
    script = File.join(@tmp, 'three.rb')
    File.write(script, "warn 'starting'\nwarn 'the test environment for this checkout is not up'\nexit 3\n")
    repo_config('runner' => 'command', 'classifier' => 'exit_code', 'command' => [RbConfig.ruby, script])
    new_repro
    run_on('--on', @shas[1])

    assert_equal ['error', 'runner could not run: the test environment for this checkout is not up'], record['runs']['subject'].values_at('status', 'reason')
    assert_equal 'could_not_check', record['verdict']
  end

  def test_an_unresolvable_commit_is_refused
    new_repro

    assert_raises(Refused) { run_on('--on', 'f' * 40) }
  end

  def test_the_command_runner_gets_substituted_placeholders_and_no_shell
    script = File.join(@tmp, 'runner.rb')
    File.write(script, "require 'json'\nFile.write(File.join(#{@tmp.inspect}, \"argv-\#{ARGV[0]}.json\"), JSON.generate(ARGV[1..]))\nexit ARGV[0].to_i\n")
    repo_config('runner' => 'command', 'classifier' => 'exit_code',
                'command' => [RbConfig.ruby, script, '1', '{rev}', '{spec_file}', '{spec_path}', '[{patch}]', '{json_out}', '{repo_dir}', '{unknown}'])
    new_repro
    run_on('--on', @shas[1], '--expect', 'parent=any')
    argv = JSON.parse(File.read(File.join(@tmp, 'argv-1.json')))

    assert_equal @shas[2], argv[0]
    assert_equal File.join(@state.dir, 'repro', 'alpha', 'spec.rb'), argv[1]
    assert_equal ['spec/alpha_spec.rb', '[]'], argv[2, 2]
    assert_match(%r{\A/.*/head\.json\z}, argv[4])
    assert_equal [@root, '{unknown}'], argv[5, 2]
    assert_equal 'failed', record['runs']['subject']['status']
    assert_equal 'command', record['runner']
  end

  def test_the_command_runner_maps_exit_codes
    script = File.join(@tmp, 'exit.rb')
    File.write(script, "exit ENV.fetch('WANT_EXIT').to_i\n")
    repo_config('runner' => 'command', 'classifier' => 'exit_code', 'command' => [RbConfig.ruby, script])
    new_repro
    { 0 => ['passed', nil], 1 => ['failed', nil], 3 => ['error', 'runner could not run'], 2 => ['error', 'exit status 2'] }.each do |code, (status, reason)|
      ENV['WANT_EXIT'] = code.to_s
      FileUtils.rm_f(record_file)
      run_on('--on', @shas[1], '--expect', 'subject=pass')
      run = record['runs']['subject']

      assert_equal [status, reason], [run['status'], run['reason']], "exit #{code}"
    end
  ensure
    ENV.delete('WANT_EXIT')
  end

  def test_the_command_runner_exit_three_is_an_error_even_with_the_rspec_classifier
    script = File.join(@tmp, 'three.rb')
    File.write(script, "exit 3\n")
    repo_config('runner' => 'command', 'classifier' => 'rspec', 'command' => [RbConfig.ruby, script])
    new_repro
    run_on('--on', @shas[1])

    assert_equal ['error', 'runner could not run'], record['runs']['subject'].values_at('status', 'reason')
  end

  def test_the_command_runner_reads_rspec_json_from_json_out
    script = File.join(@tmp, 'json.rb')
    File.write(script, "require 'json'\nFile.write(ARGV[0], JSON.generate('examples' => [{'status' => 'passed'}], 'summary' => {'example_count' => 1}))\nexit 1\n")
    repo_config('runner' => 'command', 'classifier' => 'rspec', 'command' => [RbConfig.ruby, script, '{json_out}'])
    new_repro
    run_on('--on', @shas[1])

    assert_equal 'passed', record['runs']['subject']['status']
  end

  def removal_setup(breaks: true)
    new_repro('alpha', spec: "want lib.txt=v2\n", extra: ['--without-patch', patch_file('w.patch', removal_patch('legacy.txt', 'old', 'gone')), '--removal-title', 'Drop legacy',
                                                           *(breaks ? ['--breaks-patch', patch_file('b.patch', removal_patch('lib.txt', 'v2', 'broken')), '--breaks-title', 'Break lib'] : [])])
  end

  def test_removal_mode_runs_subject_unchanged_sensitive_and_head
    removal_setup
    out = run_on('--on', @shas[1], '--without')
    rec = record

    assert_equal({ 'subject' => 'passed', 'unchanged' => 'passed', 'sensitive' => 'failed', 'head' => 'passed' }, statuses(rec))
    assert_equal({ 'subject' => 'pass', 'unchanged' => 'pass', 'sensitive' => 'fail' }, rec['expect'])
    assert_equal %w[reproduced held shown], rec.values_at('verdict', 'sanity', 'sensitivity')
    assert_equal 'removal', rec['mode_kind']
    assert_equal ['Drop legacy', ['legacy.txt'], nil, nil], rec['removal'].values_at('title', 'paths', 'change_id', 'tree')
    assert_equal ['Break lib', ['lib.txt']], rec['breaks'].values_at('title', 'paths')
    assert_match(/-old\n\+gone/, rec['removal']['patch'])
    assert_equal "alpha: reproduced (sanity held · sensitivity shown, unit) record #{File.join(@state.dir, 'repro', 'alpha.json')}\nalpha: write manual steps on the review app: review-page findings edit #{KEY} alpha --steps-file <file>\n", out
  end

  def test_removal_head_run_is_nil_when_the_subject_is_the_head
    removal_setup(breaks: false)
    run_on('--on', 'head', '--without')

    assert_nil record['runs']['head']
    assert_equal %w[none], [record['sensitivity']]
    assert_nil record['breaks']
    assert_equal %w[subject unchanged], record['runs'].except('x', 'head').keys
  end

  def test_removal_sensitive_expectation_needs_a_breaks_patch
    removal_setup(breaks: false)

    assert_raises(Refused) { run_on('--on', @shas[1], '--without', '--expect', 'sensitive=fail') }
  end

  def test_removal_needs_a_without_patch
    new_repro

    assert_raises(Refused) { run_on('--on', @shas[1], '--without') }
  end

  def test_a_patch_that_does_not_apply_is_an_error_run
    new_repro('alpha', spec: "want lib.txt=v2\n", extra: ['--without-patch', patch_file('w.patch', removal_patch('legacy.txt', 'nothing', 'gone'))])
    run_on('--on', @shas[1], '--without')

    assert_match(/patch does not apply/, record['runs']['subject']['reason'])
    assert_equal 'passed', record['runs']['unchanged']['status']
    assert_equal 3, @exit
  end

  def record_file = File.join(@state.dir, 'repro', 'alpha.json')

  def fix_file = File.join(@state.dir, 'repro', 'alpha', 'fix.json')

  def fix_json = JSON.parse(File.read(fix_file))

  def commit_on_main(files)
    put(@root, files)
    sh('git', '-C', @root, 'add', '-A')
    sh('git', '-C', @root, 'commit', '-q', '-m', 'fix')
    sh('git', '-C', @root, 'rev-parse', 'HEAD').strip
  end

  def reproduce
    new_repro
    run_on('--on', @shas[1])
  end

  def published_page(*finding_ids)
    @site = FakeSite.new
    @site.touch(KEY, 'review/meta', { 'pr' => { 'number' => 7 } })
    finding_ids.each { @site.touch(KEY, "findings/#{it}", { 'subject' => it }) }
  end

  def test_repro_new_refuses_a_finding_the_published_page_does_not_have
    published_page('beta')

    error = assert_raises(Refused) { new_repro('alpha') }

    assert_equal "no finding alpha on #{KEY}'s page; a repro belongs to one of its findings (repro upload refuses one without)", error.message
    refute File.exist?(File.join(@state.dir, 'repro', 'alpha'))
  end

  def test_repro_new_takes_a_finding_the_published_page_has
    published_page('alpha')
    new_repro('alpha')

    assert_equal 0, @exit
  end

  def test_repro_new_saves_the_repro_and_warns_when_the_page_cannot_be_reached
    @site = Object.new
    def @site.doc(*) = raise(GenerateReviewArtifact::Site::Unreachable, 'http://127.0.0.1:9: refused')
    _out, err = capture_io { @exit = GenerateReviewArtifact::ReproCommand.run(['new', KEY, 'alpha', '--spec-path', 'spec/alpha_spec.rb', '--spec-file', spec_file("x\n")], site: @site) }

    assert_equal 0, @exit
    assert_equal "review-page: could not check that alpha is a finding on the page (http://127.0.0.1:9: refused); repro upload checks it\n", err
    assert File.file?(File.join(@state.dir, 'repro', 'alpha', 'meta.json'))
  end

  def runner_that_cannot_run = repo_config('runner' => 'command', 'classifier' => 'exit_code', 'command' => [RbConfig.ruby, '-e', 'warn "no database"; exit 3'])

  def test_a_rerun_that_could_not_run_keeps_the_reproduced_record_and_its_runs
    reproduce
    kept = record
    runner_that_cannot_run
    out = run_on('--on', @shas[1])
    failed = File.join(@state.dir, 'repro', 'alpha', 'failed-runs')

    assert_equal 3, @exit
    assert_match(/\Aalpha: could_not_check .*\nalpha: kept the reproduced record; this attempt's runs are in #{Regexp.escape(failed)}\n\z/, out)
    assert_equal kept, record.except('failed_attempt')
    assert_equal({ 'on' => @shas[1], 'subject' => @shas[1], 'reason' => 'runner could not run: no database', 'runs' => failed }, record['failed_attempt'].except('at'))
    assert File.file?(kept['runs']['subject']['json'])
    assert_includes Dir.children(failed), 'subject.log'
  end

  def test_a_rerun_that_could_not_run_replaces_a_record_that_could_not_check
    runner_that_cannot_run
    new_repro
    run_on('--on', @shas[1])
    run_on('--on', @shas[1])

    assert_equal 'could_not_check', record['verdict']
    refute record.key?('failed_attempt')
  end

  def test_a_fix_check_whose_run_could_not_run_exits_three
    reproduce
    runner_that_cannot_run
    out = run_on('--on', 'fix')

    assert_equal 3, @exit
    assert_match(/\Aalpha: fix check at #{@shas[2][0, 10]}: cant_tell \(was .*\nalpha: the run at the head did not run: runner could not run: no database\n\z/, out)
  end

  def test_fix_check_stores_the_answer_without_touching_the_record
    reproduce
    before = File.binread(record_file)
    fixed = commit_on_main('lib.txt' => "v1\n")
    out = run_on('--on', 'fix', '--head', fixed)
    fix = fix_json
    check = fix['checks'][fixed]

    assert_equal 0, @exit
    assert_equal "alpha: fix check at #{fixed[0, 10]}: fixed (was #{@shas[1][0, 10]}) record #{fix_file}\n", out
    assert_equal before, File.binread(record_file)
    assert_equal({ 'sha' => @shas[1], 'spec_digest' => Digest::SHA256.hexdigest("want lib.txt=v1\n"), 'run' => record['runs']['subject'] }, fix['was'])
    assert_equal [fixed], fix['checks'].keys
    assert_equal ['fixed', [{ 'name' => 'want lib.txt=v1', 'was' => 'fail', 'now' => 'pass' }], 'passed'], [check['result'], check['examples'], check['run']['status']]
    assert_equal fixed, check['run']['commit']
    assert_match(/\A\d{4}-\d\d-\d\dT/, check['at'])
    assert_equal %w[now.json now.log], Dir.children(File.join(@state.dir, 'repro', 'alpha', 'fix-runs', fixed)).sort
    assert_equal File.join(@state.dir, 'repro', 'alpha', 'fix-runs', fixed, 'now.json'), check['run']['json']
    assert_equal [record_file], Dir.glob(File.join(@state.dir, 'repro', '*.json'))
    assert_empty Dir.children(File.join(@state.dir, 'repro')).grep(/\A\.alpha/)
  end

  def test_fix_check_at_the_review_head_reports_not_fixed
    reproduce
    out = run_on('--on', 'fix')

    assert_match(/\Aalpha: fix check at #{@shas[2][0, 10]}: not_fixed \(was /, out)
    assert_equal [@shas[2]], fix_json['checks'].keys
  end

  def test_a_second_head_keeps_the_first_check
    reproduce
    run_on('--on', 'fix')
    fixed = commit_on_main('lib.txt' => "v1\n")
    run_on('--on', 'fix', '--head', fixed)

    assert_equal [@shas[2], fixed].sort, fix_json['checks'].keys.sort
    assert_equal %w[fixed not_fixed], fix_json['checks'].values.map { it['result'] }.sort
  end

  def test_the_same_head_replaces_its_check
    reproduce
    run_on('--on', 'fix')
    fix = fix_json
    fix['checks'][@shas[2]]['result'] = 'stale'
    File.write(fix_file, JSON.generate(fix))
    run_on('--on', 'fix')

    assert_equal [@shas[2]], fix_json['checks'].keys
    assert_equal 'not_fixed', fix_json['checks'][@shas[2]]['result']
  end

  def test_fix_check_refuses_a_spec_edited_since_it_reproduced
    reproduce
    rcommand('edit', KEY, 'alpha', '--spec-file', spec_file("want lib.txt=v3\n"))

    error = assert_raises(Refused) { run_on('--on', 'fix') }

    assert_equal "the spec for alpha changed since it reproduced at #{@shas[1][0, 10]}; run repro run --on #{@shas[1]} again first", error.message
    refute File.exist?(fix_file)
  end

  def test_fix_check_refuses_a_removal_repro
    removal_setup
    run_on('--on', @shas[1], '--without')

    assert_match(/removal repro/, assert_raises(Refused) { run_on('--on', 'fix') }.message)
  end

  def test_fix_check_refuses_a_record_that_did_not_expect_the_subject_to_fail
    new_repro
    run_on('--on', @shas[1], '--expect', 'subject=pass')
    path = record_file
    File.write(path, JSON.generate(JSON.parse(File.read(path)).merge('verdict' => 'reproduced')))

    assert_match(/did not expect its subject to fail/, assert_raises(Refused) { run_on('--on', 'fix') }.message)
  end

  def test_fix_check_refuses_when_nothing_reproduced
    new_repro
    assert_match(/no reproduced record for alpha/, assert_raises(Refused) { run_on('--on', 'fix') }.message)

    run_on('--on', @shas[0])
    assert_equal 'not_reproduced', record['verdict']
    assert_match(/no reproduced record for alpha/, assert_raises(Refused) { run_on('--on', 'fix') }.message)
  end

  def test_fix_check_restores_the_reproduced_record_from_the_page
    reproduce
    reproduced = record
    @site = FakeSite.new
    doc = GenerateReviewArtifact::Reproduction.runner_doc('alpha', reproduced.merge('run_files' => { 'subject' => 'text' }), repo: 'acme/shop')
    @site.touch(KEY, 'reproduction/alpha-runner', doc)
    @site.touch(KEY, 'repro/alpha', reproduced.merge('verdict' => 'not_reproduced'))
    run_on('--on', @shas[0])
    assert_equal 'not_reproduced', record['verdict']

    out = run_on('--on', 'fix')

    assert_equal 'alpha: restored the reproduced record from the page', out.lines.first.chomp
    assert_equal 'reproduced', record['verdict']
    assert_equal reproduced['runs'].transform_values { it.except('json', 'tail') }, record['runs']
    assert_match(/not_fixed/, out.lines.last)
    assert_equal reproduced['subject'], fix_json['was']['sha']
  end

  def test_fix_check_without_a_head_needs_a_build_or_an_explicit_head
    reproduce
    File.delete(File.join(@state.dir, 'build', 'review-data.json'))

    assert_raises(Refused) { run_on('--on', 'fix') }
    run_on('--on', 'fix', '--head', @shas[2])

    assert_equal [@shas[2]], fix_json['checks'].keys
  end
end

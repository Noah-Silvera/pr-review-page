require_relative 'repro_fixture'

class ReproCheckTest < Minitest::Test
  include ReproFixture

  Refused = GenerateReviewArtifact::Commands::Refused
  Usage = GenerateReviewArtifact::ReproUsage

  def setup
    setup_repro
    @root = make_git_repo
    auto_config
  end

  def teardown = teardown_repro

  def check(*extra, pass: "want lib.txt=v2\n", fail: "want lib.txt=v1\n")
    Dir.chdir(@root) do
      rcommand('check', '--spec-path', 'spec/probe_spec.rb', '--pass-file', spec_file(pass, 'pass.txt'), '--fail-file', spec_file(fail, 'fail.txt'), *extra)
    end
  end

  def test_check_is_ok_when_the_pass_spec_passes_and_the_fail_spec_fails
    out = check

    assert_match(/\Arepro check: ok pass=passed fail=failed at #{@shas[2][0, 10]}\n\z/, out)
    assert_equal 0, @exit
  end

  def test_check_runs_the_pass_spec_with_a_patch_when_given
    out = check('--patch', patch_file('p.patch', removal_patch('legacy.txt', 'old', 'gone')))

    assert_match(/pass=passed fail=failed patch=passed/, out)
  end

  def test_check_fails_when_the_patch_does_not_apply
    error = assert_raises(Refused) { check('--patch', patch_file('p.patch', removal_patch('legacy.txt', 'nothing', 'gone'))) }

    assert_match(/patch run: errored \(patch does not apply/, error.message)
  end

  def test_check_fails_when_the_pass_spec_does_not_pass
    error = assert_raises(Refused) { check(pass: "want lib.txt=v1\n") }

    assert_match(/pass run: expected passed, got failed/, error.message)
  end

  def test_check_fails_when_the_fail_spec_errors
    error = assert_raises(Refused) { check(fail: "boom\n") }

    assert_match(/fail run: expected failed, got error \(unexpected exception class: RuntimeError\)/, error.message)
  end

  def test_check_fails_when_a_runner_writes_into_the_checkout
    script = File.join(@tmp, 'writer.rb')
    File.write(script, "File.write(File.join(ARGV[0], 'stray.txt'), 'x')\nexit(ARGV[1] == 'pass' ? 0 : 1)\n")
    repo_config('runner' => 'command', 'classifier' => 'exit_code', 'command' => [RbConfig.ruby, script, '{repo_dir}', '{spec_path}'])

    error = assert_raises(Refused) { check }

    assert_match(/the checkout changed while the runs executed/, error.message)
  end

  def test_check_with_a_command_runner_that_leaves_the_checkout_alone
    script = File.join(@tmp, 'quiet.rb')
    File.write(script, "exit(File.read(ARGV[0]).include?('v2') ? 0 : 1)\n")
    repo_config('runner' => 'command', 'classifier' => 'exit_code', 'command' => [RbConfig.ruby, script, '{spec_file}'])

    assert_match(/check: ok pass=passed fail=failed/, check)
  end

  def test_check_with_the_junit_classifier_reads_the_report
    script = File.join(@tmp, 'junit.rb')
    File.write(script, <<~'RUBY')
      failed = !File.read(ARGV[0]).include?('v2')
      File.write(ARGV[1], %(<testsuite errors="0"><testcase name="probe">#{failed ? '<failure type="Assertion"/>' : ''}</testcase></testsuite>))
      exit 0
    RUBY
    repo_config('runner' => 'command', 'classifier' => 'junit', 'command' => [RbConfig.ruby, script, '{spec_file}', '{report}'])

    assert_match(/check: ok pass=passed fail=failed/, check)
  end

  def test_check_refuses_the_junit_classifier_without_a_report_placeholder
    repo_config('runner' => 'command', 'classifier' => 'junit', 'command' => [RbConfig.ruby, '-e', 'exit 0'])
    error = assert_raises(Refused) { check }

    assert_match(/has no \{report\}/, error.message)
  end

  def test_check_takes_candidate_settings_from_a_config_file_without_saving_them
    repo_config('runner' => 'none')
    candidate = File.join(@tmp, 'candidate.json')
    File.write(candidate, JSON.generate('repro' => { 'runner' => 'auto', 'classifier' => 'rspec', 'test_command' => [RbConfig.ruby, 'fake_test.rb', '{spec_path}', '{json_out}'] }))

    assert_raises(Refused) { check }
    assert_match(/check: ok/, check('--config', candidate))
    assert_equal 'none', JSON.parse(File.read(File.join(ENV['XDG_CONFIG_HOME'], 'pr-review-page', 'config.json')))['repos']['acme/shop']['repro']['runner']
  end

  def test_check_with_runner_none_is_refused
    repo_config('runner' => 'none')

    assert_match(/not set up for acme\/shop/, assert_raises(Refused) { check }.message)
  end

  def test_check_refuses_a_checkout_of_another_repository
    sh('git', '-C', @root, 'remote', 'set-url', 'origin', 'https://github.com/other/thing.git')

    assert_match(/cannot|other\/thing/, assert_raises(Refused) { check('--repo', 'acme/shop') }.message)
  end

  def test_check_needs_its_options
    assert_raises(Usage) { rcommand('check', '--spec-path', 'a.rb') }
  end

  def test_check_leaves_uncommitted_work_in_the_checkout_alone
    File.write(File.join(@root, 'lib.txt'), "dirty\n")
    before = sh('git', '-C', @root, 'status', '--porcelain=v1')

    assert_match(/check: ok/, check(pass: "want legacy.txt=old\n", fail: "want lib.txt=v1\n"))
    assert_equal before, sh('git', '-C', @root, 'status', '--porcelain=v1')
    assert_equal "dirty\n", File.read(File.join(@root, 'lib.txt'))
  end
end

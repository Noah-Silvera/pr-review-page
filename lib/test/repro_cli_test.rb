require_relative 'repro_fixture'

class ReproCliTest < Minitest::Test
  include ReproFixture

  MAIN = File.expand_path('../main.rb', __dir__)

  def setup
    setup_repro
    cli('setup', 'done')
  end

  def teardown = teardown_repro

  def cli(*args, chdir: nil)
    env = { 'XDG_STATE_HOME' => ENV['XDG_STATE_HOME'], 'XDG_CONFIG_HOME' => ENV['XDG_CONFIG_HOME'], 'XDG_CACHE_HOME' => File.join(@tmp, 'cache'), 'REVIEW_SITE_URL' => 'http://127.0.0.1:9',
            'GIT_CONFIG_GLOBAL' => File::NULL, 'REVIEW_PAGE_EXTENSIONS' => '' }
    out, err, status = Open3.capture3(env, RbConfig.ruby, MAIN, *args, **(chdir ? { chdir: } : {}))
    [out, err, status.exitstatus]
  end

  def test_config_values_starting_with_dashes_reach_the_config_file
    out, _err, code = cli('config', 'set', '--repo', 'acme/shop', 'repro.command', '--rev', '{rev}')

    assert_equal 0, code
    assert_includes out, 'repro.command set to ["--rev","{rev}"]'
    assert_equal ['--rev', '{rev}'], JSON.parse(File.read(File.join(ENV['XDG_CONFIG_HOME'], 'pr-review-page', 'config.json')))['repos']['acme/shop']['repro']['command']
  end

  def test_repro_without_a_known_verb_is_exit_two
    _out, err, code = cli('repro', 'frobnicate')

    assert_equal 2, code
    assert_match(/repro takes one of/, err)
  end

  def test_fix_without_a_known_verb_is_exit_two
    _out, err, code = cli('fix')

    assert_equal 2, code
    assert_match(/fix takes one of walk/, err)
  end

  def test_reproduction_and_review_usage_errors_are_exit_two
    assert_equal 2, cli('reproduction')[2]
    assert_equal 2, cli('reproduction', 'put', KEY, 'f1')[2]
    assert_equal 2, cli('reproduction', 'fix', KEY, 'f1', '--head', 'abc1234', '--result', 'great')[2]
    _out, err, code = cli('review', 'list', KEY)

    assert_equal 2, code
    assert_includes err, 'review show <owner/repo/n> [--json]'
  end

  def test_reproduction_put_options_reach_the_command
    file = File.join(@tmp, 'f1.json')
    File.write(file, JSON.generate({ 'name' => 'script', 'title' => 'Script', 'verdict' => 'reproduced', 'command' => './x.sh',
                                     'runs' => [{ 'label' => 'head', 'commit' => 'abcdef1234567890', 'expected' => 'pass', 'result' => 'fail' }] }))
    _out, err, code = cli('reproduction', 'put', KEY, 'f1', '--file', file)

    refute_includes err, 'invalid option'
    assert_equal 3, code
  end

  def test_reproduction_fix_options_reach_the_command
    _out, err, code = cli('reproduction', 'fix', KEY, 'f1', '--head', 'abcdef1234567890', '--result', 'fixed')

    refute_includes err, 'invalid option'
    assert_equal 3, code
  end

  def test_repro_option_errors_are_exit_two
    assert_equal 2, cli('repro', 'list', KEY, '--bogus')[2]
  end

  def test_repro_run_without_setup_is_refused_with_exit_one
    root = make_git_repo
    link_review(root)
    spec = spec_file("want lib.txt=v1\n")
    assert_equal 0, cli('repro', 'new', KEY, 'alpha', '--spec-path', 'spec/a_spec.rb', '--spec-file', spec)[2]

    _out, err, code = cli('repro', 'run', KEY, 'alpha', '--on', @shas[1])

    assert_equal 1, code
    assert_includes err, 'reproductions are not set up for acme/shop: see config show --repo acme/shop'
  end

  def test_repro_run_prints_a_summary_and_exits_three_when_it_could_not_check
    root = make_git_repo
    link_review(root)
    auto_config
    cli('repro', 'new', KEY, 'alpha', '--spec-path', 'spec/a_spec.rb', '--spec-file', spec_file("boom\n"))

    out, _err, code = cli('repro', 'run', KEY, 'alpha', '--on', @shas[1])

    assert_equal 3, code
    assert_match(/\Aalpha: could_not_check \(unknown, unit\) record /, out)
  end

  def test_repro_run_exits_zero_for_a_reproduced_finding
    root = make_git_repo
    link_review(root)
    auto_config
    cli('repro', 'new', KEY, 'alpha', '--spec-path', 'spec/a_spec.rb', '--spec-file', spec_file("want lib.txt=v1\n"))

    out, _err, code = cli('repro', 'run', KEY, 'alpha', '--on', @shas[1])

    assert_equal 0, code
    assert_match(/\Aalpha: reproduced \(introduced, unit\) record /, out)
  end

  def test_repro_run_on_fix_with_without_or_expect_is_exit_two
    ['--without', '--expect=subject=fail'].each do |flag|
      _out, err, code = cli('repro', 'run', KEY, 'alpha', '--on', 'fix', *flag.split('=', 2))

      assert_equal 2, code, flag
      assert_match(/make no run on --on fix/, err)
    end
  end

  def test_an_extension_cannot_register_the_repro_verb
    ext = File.join(@tmp, 'ext.rb')
    File.write(ext, "GenerateReviewArtifact::Registry.register_verb('repro', usage: 'repro') { }\n")
    env = { 'REVIEW_PAGE_EXTENSIONS' => ext, 'XDG_CONFIG_HOME' => ENV['XDG_CONFIG_HOME'], 'XDG_STATE_HOME' => ENV['XDG_STATE_HOME'], 'XDG_CACHE_HOME' => File.join(@tmp, 'cache') }
    _out, err, status = Open3.capture3(env, RbConfig.ruby, MAIN, 'status', '1')

    assert_equal 2, status.exitstatus
    assert_match(/repro is a built-in verb/, err)
  end
end

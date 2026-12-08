require_relative 'repro_fixture'
require 'stringio'
require_relative '../hook_command'

class HookCommandTest < Minitest::Test
  include ReproFixture

  Hook = GenerateReviewArtifact::HookCommand
  MAIN = File.expand_path('../main.rb', __dir__)

  def setup
    setup_repro
    @checkout = File.join(@tmp, 'co')
    FileUtils.mkdir_p(File.join(@checkout, 'lib'))
    FileUtils.mkdir_p(@state.dir)
    File.write(File.join(@state.dir, 'checkout.json'), JSON.generate('dir' => @checkout))
    @envfile = File.join(@tmp, 'envfile')
  end

  def teardown = teardown_repro

  NOTHING_DUE = { 'version' => '0.7.0', 'setup_due' => false, 'upgrade' => [] }.freeze

  def hook(payload = {}, env: {}, raw: nil, refresh: -> { false }, setup: -> { NOTHING_DUE }, auto_update: -> { nil }, after_update: ->(_attended) {}, skill_version: -> { nil }, changelog: -> { CHANGELOG })
    input = StringIO.new(raw || JSON.generate({ 'session_id' => 'sess-1', 'cwd' => @checkout, 'source' => 'startup' }.merge(payload)))
    capture_io { @code = Hook.run(['session-start'], input:, env:, refresh:, setup:, auto_update:, after_update:, skill_version:, changelog:) }
  end

  VERSION = GenerateReviewArtifact::PluginInfo.version
  CHANGELOG = "# Changelog\n\n## #{VERSION}\n\n- Pages hide resolved threads.\n- Another change.\n\n## 0.0.1\n\n- Old.\n".freeze

  def announced_path = File.join(File.dirname(GenerateReviewArtifact::SetupCommand.record_path), 'changelog-announced')

  def upgrade_due(version) = { 'version' => version, 'set_up_at' => '0.6.0', 'setup_due' => false, 'upgrade' => [{ 'version' => version, 'keys' => ['dispatch.review_settle'], 'settings' => [], 'note' => 'wait before reviewing' }] }

  def cli_env(**extra) = { 'HOME' => @tmp, 'XDG_STATE_HOME' => ENV['XDG_STATE_HOME'], 'XDG_CONFIG_HOME' => ENV['XDG_CONFIG_HOME'], 'XDG_CACHE_HOME' => File.join(@tmp, 'cache') }.merge(extra.transform_keys(&:to_s))

  def build(head = 'a' * 40)
    FileUtils.mkdir_p(File.join(@state.dir, 'build'))
    File.write(File.join(@state.dir, 'build', 'review-data.json'), JSON.generate('head' => { 'sha' => head }))
  end

  def publish(url = 'http://127.0.0.1:4310/r/acme/shop/7/') = File.write(File.join(@state.dir, 'url'), "#{url}\n")

  def rounds(data) = File.write(File.join(@state.dir, 'rounds.json'), JSON.generate(data))

  def other_review(checkout_dir)
    other = GenerateReviewArtifact::State.new('acme/shop/8')
    FileUtils.mkdir_p(other.dir)
    File.write(File.join(other.dir, 'checkout.json'), JSON.generate('dir' => checkout_dir))
    File.write(File.join(other.dir, 'url'), 'http://127.0.0.1:4310/r/acme/shop/8/')
  end

  def test_the_session_id_is_exported_with_shell_quoting
    hook({ 'session_id' => "a b'c;$(x)" }, env: { 'CLAUDE_ENV_FILE' => @envfile })

    assert_equal "a b'c;$(x)", sh('sh', '-c', ". #{@envfile} && printf %s \"$REVIEW_PAGE_SESSION_ID\"")
    assert_equal 1, File.read(@envfile).lines.size
    assert_match(/\Aexport REVIEW_PAGE_SESSION_ID=/, File.read(@envfile))
  end

  def test_the_session_id_is_appended_to_existing_content
    File.write(@envfile, "export A=1\n")
    hook(env: { 'CLAUDE_ENV_FILE' => @envfile })

    assert_equal "export A=1\nexport REVIEW_PAGE_SESSION_ID=sess-1\n", File.read(@envfile)
  end

  def test_the_loaded_skill_version_is_exported_when_the_hook_runs_from_an_installed_plugin
    hook(env: { 'CLAUDE_ENV_FILE' => @envfile }, skill_version: -> { '2.0.0' })

    assert_equal "export REVIEW_PAGE_SESSION_ID=sess-1\nexport REVIEW_PAGE_SKILL_VERSION=2.0.0\n", File.read(@envfile)
  end

  def test_the_cli_warns_when_its_version_differs_from_the_loaded_skill
    _out, err, = Open3.capture3(cli_env(REVIEW_PAGE_SKILL_VERSION: '0.0.1'), RbConfig.ruby, MAIN, 'nope')
    _out, same, = Open3.capture3(cli_env(REVIEW_PAGE_SKILL_VERSION: VERSION), RbConfig.ruby, MAIN, 'nope')

    assert_includes err, "review-page: this CLI is #{VERSION} but the review-page skill loaded in this session is 0.0.1"
    assert_includes err, '/plugin update'
    refute_includes same, 'skill loaded'
  end

  def test_the_first_session_after_an_update_names_the_version_and_the_changelog_head_once
    FileUtils.mkdir_p(File.dirname(announced_path))
    File.write(announced_path, '0.0.1')
    first, = hook
    again, = hook

    assert_equal "Review page updated from 0.0.1 to #{VERSION}: Pages hide resolved threads. (CHANGELOG.md has the rest.) Mention this to the user in one line.\n", first
    assert_equal '', again
  end

  def test_a_first_install_or_an_unattended_session_says_nothing_about_an_update
    out, = hook

    assert_equal '', out
    assert_equal VERSION, File.read(announced_path)
    File.write(announced_path, '0.0.1')
    unattended, = hook(env: { 'REVIEW_PAGE_UNATTENDED' => '1' })

    assert_equal '', unattended
    assert_equal '0.0.1', File.read(announced_path)
  end

  def test_the_after_update_steps_start_and_their_failures_are_told_in_an_attended_session
    seen = []
    out, = hook(after_update: ->(attended) { seen << attended; "## Review page update steps\n\n- page-code: failed (exit 1)" })

    assert_equal [true], seen
    assert_includes out, '- page-code: failed (exit 1)'
  end

  def test_the_after_update_steps_still_start_unattended_but_nothing_is_told
    seen = []
    out, = hook(env: { 'REVIEW_PAGE_UNATTENDED' => '1' }, after_update: ->(attended) { seen << attended; 'told' })

    assert_equal [false], seen
    assert_equal '', out
  end

  def test_a_failing_after_update_start_is_reported_on_stderr_and_the_session_still_starts
    publish
    out, err = hook(after_update: ->(_attended) { raise Errno::EACCES, 'state' })

    assert_includes err, 'could not start the after-update steps'
    assert_includes out, 'Published at'
    assert_equal 0, @code
  end

  def test_the_session_id_is_exported_when_unattended_and_nothing_is_printed
    publish
    out, = hook(env: { 'CLAUDE_ENV_FILE' => @envfile, 'REVIEW_PAGE_UNATTENDED' => '1' })

    assert_equal '', out
    assert_equal "export REVIEW_PAGE_SESSION_ID=sess-1\n", File.read(@envfile)
    assert_equal 0, @code
  end

  def test_nothing_is_written_without_an_env_file_or_a_session_id
    hook
    hook({ 'session_id' => nil }, env: { 'CLAUDE_ENV_FILE' => @envfile })

    refute File.exist?(@envfile)
  end

  def test_a_published_page_is_announced_with_its_link
    publish
    build
    out, = hook

    assert_includes out, '## Review page for acme/shop/7'
    assert_includes out, 'Published at http://127.0.0.1:4310/r/acme/shop/7/'
    assert_includes out, "(#{'a' * 10})"
    assert_includes out, 'the reviewer'
  end

  def test_a_build_without_a_page_says_it_is_unpublished
    build
    out, = hook

    assert_includes out, '## Unpublished review build for acme/shop/7'
    assert_includes out, "#{@state.dir}/build"
    assert_includes out, 'review-page publish --key acme/shop/7'
  end

  def test_the_newest_round_is_reported
    publish
    rounds('round' => 2, 'reviewed_head' => 'b' * 40, 'rounds' => [{ 'round' => 1, 'at' => 't1' }, { 'round' => 2, 'at' => 't2' }])
    out, = hook

    assert_includes out, "Round 2 (the newest) was recorded at t2 against head #{'b' * 40}"
    assert_includes out, "page's Round 2 tab"
    assert_includes out, '`review-page round status acme/shop/7` tells whether another round is due'
  end

  def test_a_round_without_a_page_or_build_is_still_reported
    rounds('round' => 1, 'reviewed_head' => 'b' * 40)
    out, = hook

    assert_includes out, 'Round 1 (the newest) was recorded against head'
    refute_includes out, '## '
  end

  def test_turning_auto_update_back_on_is_said_once_in_one_section
    out, = hook(auto_update: -> { 'acme' })

    assert_includes out, '## Review page auto-update'
    assert_includes out, 'turned back on for marketplace acme'
    assert_equal 1, out.scan('## Review page auto-update').size
  end

  def test_auto_update_already_on_prints_nothing
    assert_equal ['', ''], hook(auto_update: -> { nil })
  end

  def test_auto_update_is_applied_but_not_announced_when_unattended
    called = false
    out, = hook(env: { 'REVIEW_PAGE_UNATTENDED' => '1' }, auto_update: -> { called = true && 'acme' })

    assert called
    assert_equal '', out
  end

  def test_a_failing_auto_update_never_fails_the_hook
    out, err = hook(auto_update: -> { raise 'boom' })

    assert_equal '', out
    assert_match(/could not turn on auto-update: RuntimeError: boom/, err)
    assert_equal 0, @code
  end

  def test_a_review_with_nothing_to_say_prints_nothing
    assert_equal ['', ''], hook
  end

  def test_a_directory_inside_the_checkout_matches
    publish
    out, = hook({ 'cwd' => File.join(@checkout, 'lib') })

    assert_includes out, 'Published at'
  end

  def test_a_symlinked_directory_inside_the_checkout_matches
    publish
    link = File.join(@tmp, 'link')
    File.symlink(@checkout, link)
    out, = hook({ 'cwd' => link })

    assert_includes out, 'Published at'
  end

  def test_a_sibling_with_the_same_prefix_does_not_match
    publish
    sibling = "#{@checkout}-other"
    FileUtils.mkdir_p(sibling)

    assert_equal ['', ''], hook({ 'cwd' => sibling })
  end

  def test_a_directory_outside_every_checkout_prints_nothing
    publish

    assert_equal ['', ''], hook({ 'cwd' => @tmp })
    assert_equal ['', ''], hook({ 'cwd' => File.join(@tmp, 'missing') })
    assert_equal ['', ''], hook({ 'cwd' => nil })
  end

  def test_the_deepest_checkout_wins
    publish
    other_review(File.join(@checkout, 'lib'))
    out, = hook({ 'cwd' => File.join(@checkout, 'lib') })

    assert_includes out, 'acme/shop/8'
    refute_includes out, 'acme/shop/7'
  end

  def test_two_reviews_with_the_same_checkout_print_nothing
    publish
    other_review(@checkout)

    assert_equal ['', ''], hook
  end

  def test_malformed_input_is_silent_and_exit_zero
    ['', 'not json', '[1]', '"x"'].each do |raw|
      out, err = hook(raw:, env: { 'CLAUDE_ENV_FILE' => @envfile })

      assert_equal '', out
      assert_match(/review-page: hook:/, err)
      assert_equal 0, @code
    end
    refute File.exist?(@envfile)
  end

  def test_an_unwritable_env_file_still_leaves_the_context
    publish
    out, err = hook(env: { 'CLAUDE_ENV_FILE' => File.join(@tmp, 'missing', 'envfile') })

    assert_includes out, 'Published at'
    assert_match(/could not write/, err)
  end

  def test_a_corrupt_rounds_file_keeps_the_page_message
    publish
    File.write(File.join(@state.dir, 'rounds.json'), '{')
    out, = hook

    assert_includes out, 'Published at'
    refute_includes out, 'Round'
  end

  def test_an_unknown_verb_is_a_usage_error
    assert_raises(GenerateReviewArtifact::ReproUsage) { Hook.run(['nope'], input: StringIO.new('{}'), env: {}) }
  end

  def test_the_cli_exits_zero_and_prints_nothing_on_malformed_input_even_with_a_broken_extension
    env = cli_env(REVIEW_PAGE_EXTENSIONS: File.join(@tmp, 'missing.rb'))
    out, err, status = Open3.capture3(env, RbConfig.ruby, MAIN, 'hook', 'session-start', stdin_data: 'nope')

    assert_equal 0, status.exitstatus
    assert_equal '', out
    assert_match(/review-page: hook:/, err)
  end

  def test_the_cli_prints_the_context_for_a_matching_checkout
    publish
    env = cli_env(CLAUDE_ENV_FILE: @envfile)
    out, _err, status = Open3.capture3(env, RbConfig.ruby, MAIN, 'hook', 'session-start', stdin_data: JSON.generate('session_id' => 's9', 'cwd' => @checkout))

    assert_equal 0, status.exitstatus
    assert_includes out, 'Published at'
    assert_equal "export REVIEW_PAGE_SESSION_ID=s9\n", File.read(@envfile)
  end

  def test_the_cli_rejects_an_unknown_hook_verb_with_exit_two
    _out, err, status = Open3.capture3(cli_env, RbConfig.ruby, MAIN, 'hook', 'nope', stdin_data: '{}')

    assert_equal 2, status.exitstatus
    assert_match(/hook takes session-start/, err)
  end
  def test_a_stale_service_is_restarted_and_the_session_is_told
    out, = hook(refresh: -> { true })

    assert_includes out, '## Review page server restarted'
    assert_includes out, 'was updated to'
  end

  def test_nothing_is_said_when_the_service_was_current
    out, = hook(refresh: -> { false })

    assert_equal '', out
  end

  def test_a_failing_restart_is_reported_on_stderr_and_the_review_context_still_prints
    publish
    out, err = hook(refresh: -> { raise 'no systemd' })

    assert_includes out, '## Review page for acme/shop/7'
    refute_includes out, 'restarted'
    assert_includes err, 'could not refresh the server: RuntimeError: no systemd'
    assert_equal 0, @code
  end

  def test_an_unattended_session_neither_restarts_nor_announces
    calls = []
    out, = hook(env: { 'REVIEW_PAGE_UNATTENDED' => '1' }, refresh: -> { calls << :refresh }, setup: -> { calls << :setup })

    assert_equal '', out
    assert_empty calls
  end

  def test_a_due_upgrade_is_announced_once_per_version
    first, = hook(setup: -> { upgrade_due('0.7.0') })
    again, = hook(setup: -> { upgrade_due('0.7.0') })
    next_version, = hook(setup: -> { upgrade_due('0.7.1') })

    assert_includes first, '## Review page setup'
    assert_includes first, 'upgrade due: set up at 0.6.0, now 0.7.0'
    assert_includes first, 'key dispatch.review_settle'
    assert_equal '', again
    assert_includes next_version, 'now 0.7.1'
  end

  def test_setup_due_is_announced
    out, = hook(setup: -> { { 'version' => '0.7.0', 'setup_due' => true, 'upgrade' => [] } })

    assert_includes out, 'setup due: the review page has not been set up for this user'
  end

  def test_nothing_due_prints_nothing_and_leaves_no_record
    out, = hook

    assert_equal '', out
    refute File.exist?(File.join(File.dirname(GenerateReviewArtifact::SetupCommand.record_path), 'upgrade-announced'))
  end

  def test_a_failing_setup_check_is_reported_and_does_not_stop_the_hook
    publish
    out, err = hook(setup: -> { raise JSON::ParserError, 'bad upgrades.json' })

    assert_includes out, '## Review page for acme/shop/7'
    assert_includes err, 'could not check the setup'
  end

end

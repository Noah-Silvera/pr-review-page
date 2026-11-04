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

  def hook(payload = {}, env: {}, raw: nil)
    input = StringIO.new(raw || JSON.generate({ 'session_id' => 'sess-1', 'cwd' => @checkout, 'source' => 'startup' }.merge(payload)))
    capture_io { @code = Hook.run(['session-start'], input:, env:) }
  end

  def cli_env(**extra) = { 'XDG_STATE_HOME' => ENV['XDG_STATE_HOME'], 'XDG_CONFIG_HOME' => ENV['XDG_CONFIG_HOME'] }.merge(extra.transform_keys(&:to_s))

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
end

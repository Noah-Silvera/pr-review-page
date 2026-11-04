require 'minitest/autorun'
require 'tmpdir'
require 'json'
require_relative '../state'
require_relative '../commands'

class StateTest < Minitest::Test
  State = GenerateReviewArtifact::State

  def setup
    @dir = Dir.mktmpdir
    @saved = ENV.to_h.slice('XDG_STATE_HOME')
    ENV['XDG_STATE_HOME'] = @dir
  end

  def teardown
    FileUtils.remove_entry(@dir)
    ENV.delete('XDG_STATE_HOME')
    @saved.each { |k, v| ENV[k] = v }
  end

  def put(state, name, text)
    path = File.join(state.dir, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def dead_pid
    pid = Process.spawn('true')
    Process.wait(pid)
    pid
  end

  def test_dir_layout
    assert_equal File.join(@dir, 'framework-review-page', 'reviews'), State.base
    assert_equal File.join(State.base, 'acme', 'shop', '7'), State.new('acme/shop/7').dir
  end

  def test_unsafe_keys_are_refused
    ['acme/shop', 'acme/shop/0', 'acme/shop/x', '../shop/7', 'acme/../7', 'a b/shop/7', 'acme/shop/7/8'].each do |key|
      assert_raises(GenerateReviewArtifact::Commands::Refused, key) { State.new(key) }
    end
  end

  def test_readers_are_nil_when_absent
    info = State.new('acme/shop/7').to_h

    assert_equal false, info['exists']
    assert_equal %w[built_head checkout_dir live_run url], info.slice('url', 'built_head', 'checkout_dir', 'live_run').keys.sort
    assert_nil info['url']
    assert_nil info['built_head']
    assert_nil info['checkout_dir']
    assert_nil info['live_run']
  end

  def test_readers_read_the_files
    state = State.new('acme/shop/7')
    put(state, 'url', "http://x/r/acme/shop/7/\n")
    put(state, 'build/review-data.json', JSON.generate('head' => { 'sha' => 'abc123' }))
    put(state, 'checkout.json', JSON.generate('dir' => '/work/shop'))
    info = state.to_h

    assert_equal true, info['exists']
    assert_equal 'http://x/r/acme/shop/7/', info['url']
    assert_equal 'abc123', info['built_head']
    assert_equal '/work/shop', info['checkout_dir']
    assert_equal 'acme/shop/7', info['key']
    assert_equal state.dir, info['state_dir']
  end

  def test_live_run_reports_alive_for_a_running_process
    state = State.new('acme/shop/7')
    put(state, 'live-run.json', JSON.generate('pid' => Process.pid, 'kind' => 'repro', 'started_at' => 't'))

    assert_equal({ 'pid' => Process.pid, 'kind' => 'repro', 'started_at' => 't', 'alive' => true }, state.live_run)
  end

  def test_live_run_reports_dead_for_a_reaped_process
    state = State.new('acme/shop/7')
    put(state, 'live-run.json', JSON.generate('pid' => dead_pid, 'kind' => 'repro', 'started_at' => 't'))

    assert_equal false, state.live_run['alive']
  end

  def test_parse_ref_forms
    repo = -> { 'acme/shop' }

    assert_equal 'acme/shop/123', State.parse_ref('acme/shop/123', current_repo: repo)
    assert_equal 'acme/shop/123', State.parse_ref('https://github.com/acme/shop/pull/123', current_repo: repo)
    assert_equal 'acme/shop/123', State.parse_ref('https://github.com/acme/shop/pull/123/files', current_repo: repo)
    assert_equal 'acme/shop/123', State.parse_ref('https://github.com/acme/shop/pull/123/', current_repo: repo)
    assert_equal 'acme/shop/123', State.parse_ref('123', current_repo: repo)
  end

  def test_parse_ref_refuses_anything_else
    ['', 'shop/123', 'https://example.com/acme/shop/pull/1', 'abc', '0', 'acme/shop/pull/1'].each do |text|
      assert_raises(GenerateReviewArtifact::Commands::Refused, text) { State.parse_ref(text, current_repo: -> { 'acme/shop' }) }
    end
  end

  def test_parse_ref_passes_a_current_repo_failure_through
    failing = -> { raise GenerateReviewArtifact::GitHubError, 'gh: not logged in' }

    assert_raises(GenerateReviewArtifact::GitHubError) { State.parse_ref('5', current_repo: failing) }
  end

  def test_all_lists_review_directories_sorted_by_key
    %w[zed/app/2 acme/shop/10 acme/shop/9].each { FileUtils.mkdir_p(State.new(it).dir) }
    FileUtils.mkdir_p(File.join(State.base, 'acme', 'shop', 'notes'))
    File.write(File.join(State.base, 'acme', 'shop', '11'), 'file')

    assert_equal %w[acme/shop/10 acme/shop/9 zed/app/2], State.all.map(&:key)
  end

  def test_all_is_empty_without_a_base
    assert_empty State.all
  end
end

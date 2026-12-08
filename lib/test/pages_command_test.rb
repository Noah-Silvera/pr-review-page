require 'minitest/autorun'
require 'tmpdir'
require 'json'
require 'fileutils'
require 'stringio'
require_relative '../pages_command'
require_relative 'fake_site'

class PagesCommandTest < Minitest::Test
  Pages = GenerateReviewArtifact::PagesCommand
  Commands = GenerateReviewArtifact::Commands
  STALE = 'acme/shop/7'.freeze
  FRESH = 'acme/shop/8'.freeze
  NONE = 'acme/shop/9'.freeze

  def setup
    @tmp = Dir.mktmpdir
    @saved = ENV.fetch('XDG_STATE_HOME', nil)
    ENV['XDG_STATE_HOME'] = @tmp
    @site = FakeSite.new
    [STALE, FRESH, NONE].each { FileUtils.mkdir_p(GenerateReviewArtifact::State.new(it).dir) }
    [STALE, FRESH].each { @site.put_page(it, { 'index.html' => '<html>old</html>', 'review-data.json' => JSON.generate(data(it)) }) }
    quietly { Commands.publish_page(@site, FRESH) }
  end

  def teardown
    ENV['XDG_STATE_HOME'] = @saved
    FileUtils.rm_rf(@tmp)
  end

  def data(key) = { 'pr' => { 'number' => key.split('/').last.to_i, 'repo' => 'acme/shop' }, 'head' => { 'sha' => 'c' * 40 }, 'commits' => [] }

  def quietly
    saved, $stdout = $stdout, StringIO.new
    yield
  ensure
    $stdout = saved
  end

  def pages(*args)
    out = StringIO.new
    saved, $stdout = $stdout, out
    code = Pages.run(args, site: @site)
    [code, out.string]
  ensure
    $stdout = saved
  end

  def test_refresh_puts_this_version_s_page_code_only_on_the_stale_page
    fresh_before = @site.file(FRESH, 'index.html')
    code, out = pages('refresh')

    assert_equal 0, code
    assert Commands.page_current?(@site, STALE)
    assert_equal fresh_before, @site.file(FRESH, 'index.html')
    assert_includes out, "#{STALE}: refreshed"
    assert_includes out, "#{NONE}: no page"
    refute_includes out, "#{FRESH}:"
    assert_includes out, '1 page refreshed, 1 current, 1 without a page'
  end

  def test_a_second_refresh_finds_every_page_current
    pages('refresh')
    _, out = pages('refresh')

    assert_includes out, '0 pages refreshed, 2 current, 1 without a page'
  end

  def test_a_dry_run_names_the_stale_page_and_changes_nothing
    code, out = pages('refresh', '--dry-run')

    assert_equal 0, code
    assert_equal '<html>old</html>', @site.file(STALE, 'index.html')
    assert_includes out, "#{STALE}: stale"
    assert_includes out, '1 page to refresh, 1 current, 1 without a page'
  end

  def test_a_page_with_no_data_is_counted_as_refused
    @site.put_page(STALE, { 'index.html' => '<html>old</html>' }, replace: true)
    code, out = pages('refresh')

    assert_equal 1, code
    assert_includes out, "#{STALE}: refused: no review-data.json"
  end

  def test_anything_but_refresh_is_a_usage_error
    assert_raises(GenerateReviewArtifact::ReproUsage) { Pages.run(%w[refresh --all], site: @site) }
    assert_raises(GenerateReviewArtifact::ReproUsage) { Pages.run(%w[clean], site: @site) }
  end
end

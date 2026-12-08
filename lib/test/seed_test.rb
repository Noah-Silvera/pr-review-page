require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require_relative 'sample_review'
require_relative 'fake_site'

class SeedTest < Minitest::Test
  SEED = File.expand_path('../../scripts/seed-sample-page.rb', __dir__)
  SUPPORT = File.expand_path('sample_review.rb', __dir__)

  def run_ruby(*arguments)
    Dir.mktmpdir do |dir|
      env = { 'HOME' => dir, 'XDG_CONFIG_HOME' => dir, 'XDG_STATE_HOME' => dir, 'XDG_CACHE_HOME' => dir }
      out, err, status = Open3.capture3(env, RbConfig.ruby, *arguments)
      [out, err, status.exitstatus]
    end
  end

  def test_loading_the_sample_runs_no_tests
    out, err, code = run_ruby('-r', SUPPORT, '-e', 'print defined?(Minitest::Test).inspect')

    assert_equal [0, 'nil', ''], [code, out, err]
  end

  def test_the_seed_refuses_a_site_that_is_not_local_and_runs_no_tests
    ['https://reviews.example.com', 'http://127.0.0.1.example.com:3000', 'not a url'].each do |site|
      out, err, code = run_ruby(SEED, '--site', site)

      assert_equal 1, code, site
      assert_equal "seed: refused: #{site} is not a local site; only localhost, 127.0.0.1 or ::1 is seeded\n", err
      assert_empty out
    end
  end

  def test_the_seed_needs_a_site
    _out, err, code = run_ruby(SEED)

    assert_equal [2, "usage: scripts/seed-sample-page.rb --site <http://127.0.0.1:port>\n"], [code, err]
  end

  def test_the_sample_page_is_built_and_published_with_a_few_findings
    site = FakeSite.new('http://127.0.0.1:4000')
    url = nil
    Dir.mktmpdir do |home|
      saved = ENV['XDG_STATE_HOME']
      ENV['XDG_STATE_HOME'] = home
      capture_io { url = SampleReview.seed(site) }
    ensure
      saved ? ENV['XDG_STATE_HOME'] = saved : ENV.delete('XDG_STATE_HOME')
    end

    assert_equal "#{site.page_base}/r/acme/shop/7/", url
    assert_equal %w[f1 f2 f3], site.docs('acme/shop/7', 'findings').map { it['id'] }.sort
  end
end

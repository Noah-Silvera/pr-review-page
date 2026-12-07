require 'minitest/autorun'
require 'tmpdir'
require 'json'
require_relative '../config'
require_relative '../site'
require_relative '../local_terms'

class ConfigTest < Minitest::Test
  C = GenerateReviewArtifact::Config

  def with_config(values)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'framework-review-page'))
      File.write(File.join(dir, 'framework-review-page', 'config.json'), values.is_a?(String) ? values : JSON.generate(values))
      saved = ENV.to_h.slice('XDG_CONFIG_HOME', 'REVIEW_SITE_URL', 'REVIEW_SITE_PAGE_URL', *GenerateReviewArtifact::LocalTerms::ENV_NAMES)
      saved.each_key { ENV.delete(it) }
      ENV['XDG_CONFIG_HOME'] = dir
      yield dir
    ensure
      ['XDG_CONFIG_HOME', 'REVIEW_SITE_URL', 'REVIEW_SITE_PAGE_URL', *GenerateReviewArtifact::LocalTerms::ENV_NAMES].each { ENV.delete(it) }
      ENV.update(saved)
    end
  end

  def test_the_site_comes_from_the_config_file_and_its_links_default_to_it
    with_config('site_url' => 'http://127.0.0.1:4999/') do
      site = GenerateReviewArtifact::Site.new

      assert_equal 'http://127.0.0.1:4999', site.base
      assert_equal 'http://127.0.0.1:4999', site.page_base
    end
  end

  def test_the_config_file_can_set_the_link_address_apart_from_the_site
    with_config('site_url' => 'http://10.0.0.5:4310', 'page_url' => 'https://reviews.example.test') do
      assert_equal 'https://reviews.example.test', GenerateReviewArtifact::Site.new.page_base
    end
  end

  def test_an_environment_variable_beats_the_config_file
    with_config('site_url' => 'http://127.0.0.1:4999') do
      ENV['REVIEW_SITE_URL'] = 'http://127.0.0.1:5000'

      assert_equal 'http://127.0.0.1:5000', GenerateReviewArtifact::Site.new.base
    end
  end

  def test_the_terms_list_comes_from_the_config_file
    with_config({}) do |dir|
      terms = File.join(dir, 'terms.txt')
      File.write(terms, "secret-host\n")
      File.write(File.join(dir, 'framework-review-page', 'config.json'), JSON.generate('terms_file' => terms))

      assert_equal ['secret-host'], GenerateReviewArtifact::LocalTerms.load
    end
  end

  def test_the_terms_file_variable_wins_over_the_older_name_which_still_works
    with_config({}) do |dir|
      File.write(File.join(dir, 'new.txt'), "new-host\n")
      File.write(File.join(dir, 'old.txt'), "old-host\n")
      ENV['GENERATE_REVIEW_ARTIFACT_LOCAL_TERMS'] = File.join(dir, 'old.txt')

      assert_equal ['old-host'], GenerateReviewArtifact::LocalTerms.load

      ENV['REVIEW_PAGE_TERMS_FILE'] = File.join(dir, 'new.txt')

      assert_equal ['new-host'], GenerateReviewArtifact::LocalTerms.load
    end
  end

  def test_without_a_config_file_the_built_in_default_is_used
    with_config({}) do |dir|
      FileUtils.rm(File.join(dir, 'framework-review-page', 'config.json'))

      assert_equal 'fallback', C.value('site_url', 'REVIEW_SITE_URL', 'fallback')
    end
  end

  def test_a_broken_config_file_is_refused_with_its_path
    with_config('{ not json') do |dir|
      error = assert_raises(C::Invalid) { C.value('site_url', 'REVIEW_SITE_URL') }

      assert_includes error.message, File.join(dir, 'framework-review-page', 'config.json')
    end
  end

  def test_a_nested_value_is_read_by_path_and_a_missing_or_wrong_shaped_one_is_nil
    with_config('server' => { 'bind' => '127.0.0.1:4310' }, 'watch' => 5) do
      assert_equal '127.0.0.1:4310', C.dig('server', 'bind')
      assert_nil C.dig('server', 'db')
      assert_nil C.dig('watch', 'interval')
      assert_nil C.dig('dispatch', 'review_command')
    end
  end
end

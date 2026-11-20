require 'tmpdir'
require 'fileutils'
require_relative 'gem_archive_fixture'
require_relative '../gem_index'
require_relative '../gem_links'

class GemLinksTest < Minitest::Test
  GemLinks = GenerateReviewArtifact::GemLinks
  GemIndex = GenerateReviewArtifact::GemIndex

  ERROR_SOURCE = GemArchiveFixture::ERROR_SOURCE
  REFUND_SOURCE = "module Spree\n  class Refund < Spree::Base\n  end\nend\n".freeze

  def setup
    @cache = Dir.mktmpdir
  end

  def teardown
    FileUtils.rm_rf(@cache)
  end

  def lockfile(*specs, git: nil, private: nil)
    sections = []
    sections << "GIT\n  remote: #{git[0]}\n  revision: #{git[1]}\n  specs:\n#{git[2..].map { "    #{it}\n" }.join}" if git
    sections << "GEM\n  remote: https://enterprise.contribsys.com/\n  specs:\n#{private.map { "    #{it}\n" }.join}" if private
    sections << "GEM\n  remote: https://rubygems.org/\n  specs:\n#{specs.map { "    #{it}\n      dependency (>= 1)\n" }.join}" unless specs.empty?
    sections.join("\n")
  end

  def links(fetcher) = GemLinks.new(fetcher:, cache_dir: @cache)

  def faraday_fetcher(**) = GemArchiveFixture.faraday_fetcher(**)

  FARADAY_LOCK = "GEM\n  remote: https://rubygems.org/\n  specs:\n    faraday (2.14.0)\n".freeze

  def faraday_target(line: 5)
    { 'repo' => 'lostisland/faraday', 'sha' => 'a' * 40, 'path' => 'lib/faraday/error.rb', 'anchor' => "#L#{line}", 'blob' => GemIndex.blob_sha(ERROR_SOURCE) }
  end

  def test_a_rubygems_gem_links_through_its_v_tag
    fetcher = faraday_fetcher

    assert_equal [faraday_target, nil], links(fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
    assert_equal [[:gem_file, 'faraday-2.14.0'], [:gem_info, 'faraday', '2.14.0'], [:commit_for, 'lostisland/faraday', 'v2.14.0'], [:tarball, 'lostisland/faraday', 'a' * 40]], fetcher.calls
  end

  def test_a_plain_number_tag_is_the_fallback
    fetcher = faraday_fetcher(tags: { ['lostisland/faraday', '2.14.0'] => 'a' * 40 })

    assert_equal [faraday_target, nil], links(fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
    assert_equal [[:commit_for, 'lostisland/faraday', 'v2.14.0'], [:commit_for, 'lostisland/faraday', '2.14.0']], fetcher.calls.select { it.first == :commit_for }
  end

  def test_homepage_is_used_when_the_source_code_uri_is_not_on_github
    fetcher = faraday_fetcher(source: 'https://git.example.com/faraday')
    fetcher.instance_variable_get(:@infos)[%w[faraday 2.14.0]]['homepage_uri'] = 'https://github.com/lostisland/faraday.git#readme'

    assert_equal [faraday_target, nil], links(fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
  end

  def test_a_platform_variant_is_indexed_once_and_tagged_by_its_number
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    faraday (2.14.0)\n    faraday (2.14.0-java)\n"
    fetcher = faraday_fetcher

    assert_equal [faraday_target, nil], links(fetcher).resolve('Faraday::ConnectionFailed', lock)
    assert_equal [[:gem_file, 'faraday-2.14.0']], fetcher.calls.select { it.first == :gem_file }
  end

  def test_a_platform_only_gem_is_fetched_with_its_platform
    fetcher = faraday_fetcher
    fetcher.instance_variable_get(:@gems)['faraday-2.14.0-java'] = fetcher.instance_variable_get(:@gems).delete('faraday-2.14.0')

    assert_equal [faraday_target, nil], links(fetcher).resolve('Faraday::ConnectionFailed', "GEM\n  remote: https://rubygems.org/\n  specs:\n    faraday (2.14.0-java)\n")
    assert_includes fetcher.calls, [:gem_info, 'faraday', '2.14.0']
  end

  def test_a_git_gem_links_at_its_lockfile_revision
    revision = 'b' * 40
    files = { 'lib/avatax/error.rb' => "module SolidusAvataxCertified\n  class RequestError < StandardError\n  end\nend\n" }
    fetcher = StubFetcher.new(tarballs: { ['acme/avatax', revision] => GemArchiveFixture.tarball('acme-avatax-bbbbbbb', files) })
    lock = lockfile(git: ['https://github.com/acme/avatax.git', revision, 'solidus_avatax_certified (1.0.0)'])

    assert_equal [{ 'repo' => 'acme/avatax', 'sha' => revision, 'path' => 'lib/avatax/error.rb', 'anchor' => '#L2', 'blob' => GemIndex.blob_sha(files['lib/avatax/error.rb']) }, nil],
                 links(fetcher).resolve('SolidusAvataxCertified::RequestError', lock)
    assert_equal [[:tarball, 'acme/avatax', revision]], fetcher.calls
  end

  def test_a_git_gem_whose_remote_is_not_github_has_no_public_source
    lock = lockfile(git: ['https://git.example.com/acme/thing.git', 'c' * 40, 'thing_core (1.0.0)'])

    assert_equal [nil, 'no public source: thing_core'], links(StubFetcher.new).resolve('ThingCore::Error', lock)
  end

  def test_a_namespace_no_gem_name_matches_links_through_the_github_monorepo_path
    gems = { 'solidus_core-4.1.0' => GemArchiveFixture.gem_file('app/models/spree/refund.rb' => REFUND_SOURCE), 'solidus_api-4.1.0' => GemArchiveFixture.gem_file('lib/spree/api.rb' => "module Spree\n  module Api\n  end\nend\n") }
    tarball = GemArchiveFixture.tarball('solidusio-solidus-ddddddd', 'core/app/models/spree/refund.rb' => REFUND_SOURCE, 'api/lib/spree/api.rb' => "module Spree\nend\n")
    fetcher = StubFetcher.new(gems:, infos: { %w[solidus_core 4.1.0] => { 'source_code_uri' => 'https://github.com/solidusio/solidus' } }, tags: { ['solidusio/solidus', 'v4.1.0'] => 'd' * 40 }, tarballs: { ['solidusio/solidus', 'd' * 40] => tarball })
    lock = lockfile('solidus_api (4.1.0)', 'solidus_core (4.1.0)')

    assert_equal [{ 'repo' => 'solidusio/solidus', 'sha' => 'd' * 40, 'path' => 'core/app/models/spree/refund.rb', 'anchor' => '#L2', 'blob' => GemIndex.blob_sha(REFUND_SOURCE) }, nil],
                 links(fetcher).resolve('Spree::Refund', lock)
  end

  def test_several_definitions_resolve_by_the_conventional_path
    source = "module Widget\n  class Thing\n  end\nend\n"
    files = { 'lib/widget/legacy.rb' => source, 'lib/widget/thing.rb' => source }
    fetcher = StubFetcher.new(gems: { 'widget-1.0.0' => GemArchiveFixture.gem_file(files) }, infos: { %w[widget 1.0.0] => { 'source_code_uri' => 'https://github.com/acme/widget' } },
                              tags: { ['acme/widget', 'v1.0.0'] => 'e' * 40 }, tarballs: { ['acme/widget', 'e' * 40] => GemArchiveFixture.tarball('acme-widget-eeeeeee', files) })
    target, = links(fetcher).resolve('Widget::Thing', "GEM\n  remote: https://rubygems.org/\n  specs:\n    widget (1.0.0)\n")

    assert_equal ['lib/widget/thing.rb', '#L2'], target.values_at('path', 'anchor')
  end

  def test_several_definitions_without_a_conventional_path_are_ambiguous
    source = "module Widget\n  class Thing\n  end\nend\n"
    files = { 'lib/widget/a.rb' => source, 'lib/widget/b.rb' => source }
    fetcher = StubFetcher.new(gems: { 'widget-1.0.0' => GemArchiveFixture.gem_file(files) })

    assert_equal [nil, 'ambiguous: 2 candidates'], links(fetcher).resolve('Widget::Thing', "GEM\n  remote: https://rubygems.org/\n  specs:\n    widget (1.0.0)\n")
    assert_equal [[:gem_file, 'widget-1.0.0']], fetcher.calls
  end

  def test_a_class_reopened_inside_one_file_is_one_definition
    source = "module Widget\n  class Thing\n  end\n  class Thing\n  end\nend\n"
    fetcher = StubFetcher.new(gems: { 'widget-1.0.0' => GemArchiveFixture.gem_file('lib/widget/thing.rb' => source) }, infos: { %w[widget 1.0.0] => { 'homepage_uri' => 'https://github.com/acme/widget' } },
                              tags: { ['acme/widget', '1.0.0'] => 'e' * 40 }, tarballs: { ['acme/widget', 'e' * 40] => GemArchiveFixture.tarball('acme-widget-eeeeeee', 'lib/widget/thing.rb' => source) })
    target, = links(fetcher).resolve('Widget::Thing', "GEM\n  remote: https://rubygems.org/\n  specs:\n    widget (1.0.0)\n")

    assert_equal '#L2', target['anchor']
  end

  def test_a_gem_without_a_github_source
    fetcher = faraday_fetcher(source: 'https://example.com/faraday')
    fetcher.instance_variable_get(:@infos)[%w[faraday 2.14.0]]['homepage_uri'] = 'https://lostisland.github.io/faraday'

    assert_equal [nil, 'no GitHub source for faraday'], links(fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
    assert_empty fetcher.calls.select { it.first == :tarball }
  end

  def test_a_version_without_a_tag
    assert_equal [nil, 'no tag for faraday 2.14.0'], links(faraday_fetcher(tags: {})).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
  end

  def test_a_name_missing_from_the_github_tree_at_the_tag
    fetcher = faraday_fetcher(tarball_files: { 'lib/faraday/other.rb' => "module Faraday\nend\n" })

    assert_equal [nil, 'not on GitHub at v2.14.0'], links(fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
  end

  def test_several_definitions_on_github_prefer_the_gem_path
    files = { 'lib/faraday/error.rb' => ERROR_SOURCE, 'lib/faraday/legacy.rb' => "module Faraday\n  class ConnectionFailed\n  end\nend\n" }
    target, = links(faraday_fetcher(tarball_files: files)).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)

    assert_equal ['lib/faraday/error.rb', '#L5'], target.values_at('path', 'anchor')
  end

  def test_several_definitions_on_github_none_of_them_the_gem_path_are_ambiguous
    files = { 'a/lib/faraday/error.rb' => ERROR_SOURCE, 'b/lib/faraday/error.rb' => ERROR_SOURCE }

    assert_equal [nil, 'ambiguous: 2 candidates'], links(faraday_fetcher(tarball_files: files)).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
  end

  def test_a_private_gem_named_after_the_namespace
    lock = lockfile('faraday (2.14.0)', private: ['sidekiq-ent (7.3.0)', 'sidekiq-pro (7.3.1)', 'other-pro (1.0.0)'])

    assert_equal [nil, 'no public source: sidekiq-ent, sidekiq-pro'], links(faraday_fetcher).resolve('Sidekiq::Limiter', lock)
  end

  def test_a_name_in_no_gem_is_not_found
    assert_equal [nil, 'not found'], links(faraday_fetcher).resolve('Nothing::Here', FARADAY_LOCK)
  end

  def test_a_gem_that_failed_to_fetch_is_named_when_nothing_else_defines_the_name
    fetcher = faraday_fetcher(failing: ['faraday-2.14.0'])

    assert_equal [nil, 'could not fetch faraday'], links(fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
  end

  def test_long_lists_of_failed_gems_are_shortened
    names = %w[a b c d e f g]
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n#{names.map { "    #{it} (1.0.0)\n" }.join}"

    assert_equal [nil, 'could not fetch a, b, c, d, e and 2 more'], links(StubFetcher.new).resolve('Nothing::Here', lock)
  end

  def test_one_failing_gem_does_not_stop_the_others
    fetcher = faraday_fetcher(failing: ['broken-1.0.0'])
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    broken (1.0.0)\n    faraday (2.14.0)\n"

    assert_equal [faraday_target, nil], links(fetcher).resolve('Faraday::ConnectionFailed', lock)
    assert_equal [nil, 'could not fetch broken'], links(fetcher).resolve('Nothing::Here', lock)
  end

  def test_a_failing_rubygems_metadata_call_names_the_gem
    fetcher = faraday_fetcher
    fetcher.instance_variable_get(:@infos).clear

    assert_equal [nil, 'could not fetch faraday'], links(fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
  end

  def test_a_failing_tarball_names_the_gem
    fetcher = faraday_fetcher(failing: ['lostisland/faraday@' + ('a' * 40)])

    assert_equal [nil, 'could not fetch faraday'], links(fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
  end

  def test_an_unreadable_archive_counts_as_a_failed_fetch
    fetcher = StubFetcher.new(gems: { 'faraday-2.14.0' => GemArchiveFixture.tar('data.tar.gz' => 'garbage') })

    assert_equal [nil, 'could not fetch faraday'], links(fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
  end

  def test_the_lockfile_is_indexed_once_per_text
    fetcher = faraday_fetcher
    gem_links = links(fetcher)
    gem_links.resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
    gem_links.resolve('Faraday::Error', FARADAY_LOCK)
    gem_links.resolve('Faraday::ConnectionFailed', FARADAY_LOCK)

    assert_equal 1, fetcher.calls.count { it.first == :gem_file }
    assert_equal 1, fetcher.calls.count { it.first == :tarball }
  end

  def test_indexes_are_cached_on_disk_and_reused
    links(faraday_fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
    again = faraday_fetcher

    assert_equal [faraday_target, nil], links(again).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
    assert_empty again.calls.select { %i[gem_file tarball].include?(it.first) }
    assert_equal %w[github/lostisland/faraday/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.json rubygems/faraday-2.14.0.json], Dir.glob('**/*.json', base: @cache).sort
  end

  def test_the_cache_holds_only_the_index
    links(faraday_fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
    cached = JSON.parse(File.read(File.join(@cache, 'rubygems', 'faraday-2.14.0.json')))

    assert_equal %w[defs blobs], cached.keys
    assert_equal [['lib/faraday/error.rb', 5]], cached['defs']['Faraday::ConnectionFailed']
    assert_empty Dir.glob('**/*.tmp', base: @cache)
  end

  def test_failures_are_not_cached
    links(faraday_fetcher(failing: ['faraday-2.14.0'])).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)

    assert_empty Dir.glob('**/*.json', base: @cache)
    assert_equal [faraday_target, nil], links(faraday_fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
  end

  def test_a_corrupt_cache_file_is_rebuilt
    FileUtils.mkdir_p(File.join(@cache, 'rubygems'))
    File.write(File.join(@cache, 'rubygems', 'faraday-2.14.0.json'), '{broken')

    assert_equal [faraday_target, nil], links(faraday_fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
  end

  def test_unsafe_names_in_a_lockfile_are_never_fetched
    fetcher = StubFetcher.new
    lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    ../../evil (1.0.0)\n    fine (1.0/../2)\n"

    assert_equal [nil, 'not found'], links(fetcher).resolve('Nothing::Here', lock)
    assert_empty fetcher.calls
  end

  def test_a_git_remote_with_a_dot_segment_is_never_fetched
    lock = lockfile(git: ['https://github.com/../...git', 'c' * 40, 'thing_core (1.0.0)'])
    fetcher = StubFetcher.new

    assert_equal [nil, 'no public source: thing_core'], links(fetcher).resolve('ThingCore::Error', lock)
    assert_empty fetcher.calls
  end

  def test_a_github_source_with_a_dot_segment_is_not_a_github_source
    fetcher = faraday_fetcher(source: 'https://github.com/../faraday')

    assert_equal [nil, 'no GitHub source for faraday'], links(fetcher).resolve('Faraday::ConnectionFailed', FARADAY_LOCK)
    assert_empty fetcher.calls.select { it.first == :tarball }
  end
end

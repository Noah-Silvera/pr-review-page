require 'minitest/autorun'
require_relative '../gem_sources'

class GemSourcesTest < Minitest::Test
  GemSources = GenerateReviewArtifact::GemSources

  LOCKFILE = <<~LOCK
    GIT
      remote: https://github.com/acme/solidus_avatax_certified.git
      revision: 0123456789abcdef0123456789abcdef01234567
      branch: main
      specs:
        solidus_avatax_certified (1.2.3)
          solidus_core (>= 3.0)

    GIT
      remote: https://example.com/other/thing.git
      revision: fedcba9876543210fedcba9876543210fedcba98
      specs:
        thing (0.1.0)

    PATH
      remote: engines/shop
      specs:
        shop (0.0.1)
          rails

    GEM
      remote: https://enterprise.contribsys.com/
      specs:
        sidekiq-ent (7.3.0)
          sidekiq (>= 7.3.0)
        sidekiq-pro (7.3.1)

    GEM
      remote: https://rubygems.org/
      specs:
        faraday (2.14.0)
          faraday-net_http (>= 2.0, < 3.5)
          json
        nokogiri (1.18.10)
          mini_portile2 (~> 2.8.2)
        nokogiri (1.18.10-x86_64-linux)
          racc (~> 1.4)
        racc (1.8.1)

    PLATFORMS
      ruby
      x86_64-linux

    DEPENDENCIES
      faraday
      nokogiri

    BUNDLED WITH
       2.6.2
  LOCK

  def sources = GemSources.parse(LOCKFILE)

  def named(name, version = nil) = sources.find { it.name == name && (version.nil? || it.version == version) }

  def test_git_gem_carries_remote_and_revision
    assert_equal GemSources::Source.new('solidus_avatax_certified', '1.2.3', :git, 'https://github.com/acme/solidus_avatax_certified.git', '0123456789abcdef0123456789abcdef01234567'), named('solidus_avatax_certified')
  end

  def test_git_gem_on_another_host_is_still_a_git_source
    assert_equal [:git, 'https://example.com/other/thing.git'], named('thing').to_h.values_at(:source, :remote)
  end

  def test_rubygems_remote_marks_rubygems_sources
    assert_equal [:rubygems, 'https://rubygems.org/', nil], named('faraday').to_h.values_at(:source, :remote, :revision)
    assert_equal '2.14.0', named('faraday').version
  end

  def test_other_gem_remote_is_private
    assert_equal [:private, :private], [named('sidekiq-ent'), named('sidekiq-pro')].map(&:source)
    assert_equal 'https://enterprise.contribsys.com/', named('sidekiq-ent').remote
  end

  def test_platform_variants_keep_their_version_verbatim
    assert_equal ['1.18.10', '1.18.10-x86_64-linux'], sources.select { it.name == 'nokogiri' }.map(&:version)
  end

  def test_dependency_lines_and_other_sections_are_not_specs
    assert_equal %w[solidus_avatax_certified thing sidekiq-ent sidekiq-pro faraday nokogiri nokogiri racc], sources.map(&:name)
  end

  def test_path_sections_are_ignored
    assert_nil named('shop')
  end

  def test_empty_and_nil_text
    assert_empty GemSources.parse('')
    assert_empty GemSources.parse(nil)
  end
end

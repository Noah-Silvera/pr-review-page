require 'minitest/autorun'
require 'rubygems/package'
require 'stringio'
require 'zlib'

module GemArchiveFixture
  ERROR_SOURCE = "module Faraday\n  class Error < StandardError\n  end\n\n  class ConnectionFailed < Error\n  end\nend\n".freeze

  module_function

  def tar(files)
    io = StringIO.new
    Gem::Package::TarWriter.new(io) { |writer| files.each { |path, text| writer.add_file_simple(path, 0o644, text.bytesize) { it.write(text) } } }
    io.string
  end

  def gzip(data)
    io = StringIO.new
    Zlib::GzipWriter.wrap(io) { it.write(data) }
    io.string
  end

  def gem_file(files) = tar('metadata.gz' => gzip('--- {}'), 'data.tar.gz' => gzip(tar(files)))

  def tarball(prefix, files) = gzip(tar(files.transform_keys { "#{prefix}/#{it}" }))

  def faraday_fetcher(tags: { ['lostisland/faraday', 'v2.14.0'] => 'a' * 40 }, tarball_files: { 'lib/faraday/error.rb' => ERROR_SOURCE }, source: 'https://github.com/lostisland/faraday/tree/v2.14.0', **extra)
    StubFetcher.new(gems: { 'faraday-2.14.0' => gem_file('lib/faraday/error.rb' => ERROR_SOURCE) },
                    infos: { %w[faraday 2.14.0] => { 'source_code_uri' => source, 'homepage_uri' => 'https://lostisland.github.io/faraday' } },
                    tags:, tarballs: { ['lostisland/faraday', 'a' * 40] => tarball('lostisland-faraday-aaaaaaa', tarball_files) }, **extra)
  end
end

class StubFetcher
  attr_reader :calls

  def initialize(gems: {}, infos: {}, tags: {}, tarballs: {}, failing: [])
    @gems = gems
    @infos = infos
    @tags = tags
    @tarballs = tarballs
    @failing = failing
    @calls = []
  end

  def gem_file(name_version)
    @calls << [:gem_file, name_version]
    raise GenerateReviewArtifact::GemLinks::FetchError, "no #{name_version}" if @failing.include?(name_version) || !@gems.key?(name_version)

    @gems.fetch(name_version)
  end

  def gem_info(name, number)
    @calls << [:gem_info, name, number]
    @infos.fetch([name, number]) { raise GenerateReviewArtifact::GemLinks::FetchError, "no info for #{name} #{number}" }
  end

  def commit_for(repo, tag)
    @calls << [:commit_for, repo, tag]
    @tags[[repo, tag]]
  end

  def tarball(repo, sha)
    @calls << [:tarball, repo, sha]
    raise GenerateReviewArtifact::GemLinks::FetchError, "no tarball #{repo} #{sha}" if @failing.include?("#{repo}@#{sha}") || !@tarballs.key?([repo, sha])

    @tarballs.fetch([repo, sha])
  end
end

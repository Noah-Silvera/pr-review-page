require 'erb'
require 'fileutils'
require 'json'
require 'net/http'
require 'open3'
require 'stringio'
require_relative 'gem_index'
require_relative 'gem_sources'

module GenerateReviewArtifact
  class GemLinks
    FetchError = Class.new(StandardError)

    Unit = Struct.new(:key, :source, :names)
    Found = Struct.new(:unit, :path, :line, :blob)

    GIT_REMOTE = %r{\Ahttps://github\.com/(?<repo>[\w.-]+/[\w.-]+?)(?:\.git)?/?\z}
    GITHUB_URL = %r{\Ahttps?://(?:www\.)?github\.com/(?<repo>[\w.-]+/[\w.-]+?)(?:\.git)?(?:[/#?].*)?\z}
    NAME = /\A[\w.-]+\z/
    VERSION = /\A[\w.+-]+\z/
    REVISION = /\A\h{7,64}\z/
    THREADS = 16
    SHOWN = 5

    class Fetcher
      TIMEOUT = 30
      REDIRECTS = 5
      NETWORK_ERRORS = [SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError].freeze

      def gem_file(name_version) = get("https://rubygems.org/gems/#{name_version}.gem")

      def gem_info(name, number)
        JSON.parse(get("https://rubygems.org/api/v2/rubygems/#{name}/versions/#{number}.json"))
      rescue JSON::ParserError => e
        raise FetchError, "rubygems.org answered with invalid JSON: #{e.message}"
      end

      def commit_for(repo, tag)
        out, err, status = Open3.capture3('gh', 'api', "repos/#{repo}/commits/#{ERB::Util.url_encode(tag)}", '--jq', '.sha')
        sha = out.strip
        return sha if status.success? && sha.match?(REVISION)
        return nil if status.success? || err.match?(/HTTP (?:404|422)/)

        raise FetchError, "gh api commits #{repo}@#{tag}: #{err.strip}"
      rescue SystemCallError => e
        raise FetchError, "gh: #{e.message}"
      end

      def tarball(repo, sha)
        out, err, status = Open3.capture3('gh', 'api', "repos/#{repo}/tarball/#{sha}", binmode: true)
        raise FetchError, "gh api tarball #{repo}: #{err.dup.force_encoding(Encoding::UTF_8).scrub.strip}" unless status.success?

        out
      rescue SystemCallError => e
        raise FetchError, "gh: #{e.message}"
      end

      private

      def get(url, redirects = REDIRECTS)
        uri = URI(url)
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: TIMEOUT, read_timeout: TIMEOUT) { it.request(Net::HTTP::Get.new(uri)) }
        case response
        when Net::HTTPSuccess then response.body.b
        when Net::HTTPRedirection
          location = URI.join(url, response['location']).to_s
          raise FetchError, "too many redirects from #{url}" if redirects.zero? || !location.start_with?('https://')

          get(location, redirects - 1)
        else raise FetchError, "#{url} answered HTTP #{response.code}"
        end
      rescue *NETWORK_ERRORS => e
        raise FetchError, "#{url}: #{e.message}"
      end
    end

    def initialize(fetcher:, cache_dir:)
      @fetcher = fetcher
      @cache_dir = cache_dir
      @lock = Mutex.new
      @loaded = {}
      @states = {}
      @resolved = {}
      @infos = {}
      @tags = {}
    end

    def resolve(full_name, lockfile_text)
      @resolved[[full_name, lockfile_text]] ||= begin
        state = state_for(lockfile_text)
        found = state[:units].flat_map { definitions(it, full_name) }
        found.empty? ? missing(state, full_name) : located(found, full_name)
      end
    end

    private

    def missing(state, full_name)
      root = underscore(full_name.split('::').first)
      private_names = state[:closed].select { it.start_with?(root) }
      return [nil, "no public source: #{private_names.join(', ')}"] if private_names.any?
      return [nil, "could not fetch #{names_list(state[:failed])}"] if state[:failed].any?

      [nil, 'not found']
    end

    def names_list(names) = names.size > SHOWN ? "#{names.first(SHOWN).join(', ')} and #{names.size - SHOWN} more" : names.join(', ')

    def located(found, full_name)
      tail = "/#{full_name.split('::').map { underscore(it) }.join('/')}.rb"
      chosen, reason = choose(found) { it.path.end_with?(tail) }
      return [nil, reason] unless chosen

      source = chosen.unit.source
      return [{ 'repo' => source.remote[GIT_REMOTE, :repo], 'sha' => source.revision, 'path' => chosen.path, 'anchor' => "#L#{chosen.line}", 'blob' => chosen.blob }, nil] if source.source == :git

      on_github(source, chosen, full_name)
    end

    def on_github(source, chosen, full_name)
      number = number_of(source.version)
      repo = github_repo(source.name, number)
      return [nil, "no GitHub source for #{source.name}"] unless repo

      tag, sha = tag_commit(repo, number)
      return [nil, "no tag for #{source.name} #{number}"] unless sha

      index = tarball_index(repo, sha)
      found = index['defs'].fetch(full_name, []).uniq(&:first).map { |path, line| Found.new(nil, path, line, index['blobs'][path]) }
      return [nil, "not on GitHub at #{tag}"] if found.empty?

      match, reason = choose(found) { it.path == chosen.path || it.path.end_with?("/#{chosen.path}") }
      return [nil, reason] unless match

      [{ 'repo' => repo, 'sha' => sha, 'path' => match.path, 'anchor' => "#L#{match.line}", 'blob' => match.blob }, nil]
    rescue FetchError
      [nil, "could not fetch #{source.name}"]
    end

    def choose(found, &preferred)
      return [found.first, nil] if found.size == 1

      matching = found.select(&preferred)
      return [matching.first, nil] if matching.size == 1

      [nil, "ambiguous: #{found.size} candidates"]
    end

    def github_repo(name, number)
      info = @infos[[name, number]] ||= @fetcher.gem_info(name, number)
      info.values_at('source_code_uri', 'homepage_uri').filter_map { it.to_s[GITHUB_URL, :repo] }.find { safe_repo?(it) }
    end

    def safe_repo?(repo) = repo.to_s.split('/').none? { it.match?(/\A\.+\z/) }

    def tag_commit(repo, number)
      ["v#{number}", number].each do |tag|
        sha = @tags.fetch([repo, tag]) { @tags[[repo, tag]] = @fetcher.commit_for(repo, tag) }
        return [tag, sha] if sha
      end
      nil
    end

    def number_of(version) = version.split('-', 2).first

    def underscore(segment) = segment.gsub(/([A-Z\d]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase

    def definitions(unit, full_name)
      index = @loaded[unit.key]
      return [] unless index.is_a?(Hash)

      index['defs'].fetch(full_name, []).uniq(&:first).map { |path, line| Found.new(unit, path, line, index['blobs'][path]) }
    end

    def state_for(text)
      @states[text] ||= begin
        sources = GemSources.parse(text)
        open, closed = sources.partition { fetchable?(it) }
        units = platform_free(open).group_by { key_for(it) }.map { |key, group| Unit.new(key, group.first, group.map(&:name)) }
        { units:, closed: closed.map(&:name).uniq, failed: index_all(units) }
      end
    end

    def platform_free(sources)
      sources.group_by { [it.source, it.name, number_of(it.version)] }.map { |_, group| group.find { it.version == number_of(it.version) } || group.first }
    end

    def fetchable?(source)
      case source.source
      when :rubygems then source.name.match?(NAME) && source.version.match?(VERSION)
      when :git then source.remote.match?(GIT_REMOTE) && safe_repo?(source.remote[GIT_REMOTE, :repo]) && source.revision.to_s.match?(REVISION)
      else false
      end
    end

    def key_for(source) = source.source == :git ? "github/#{source.remote[GIT_REMOTE, :repo]}/#{source.revision}" : "rubygems/#{source.name}-#{source.version}"

    def index_all(units)
      queue = Queue.new
      units.each { queue << it }
      queue.close
      Array.new([THREADS, units.size].min) { Thread.new { drain(queue) } }.flat_map(&:value)
    end

    def drain(queue)
      failed = []
      while (unit = queue.pop)
        failed.concat(attempt(unit))
      end
      failed
    end

    def attempt(unit)
      load_unit(unit)
      []
    rescue FetchError
      unit.names
    end

    def load_unit(unit)
      source = unit.source
      if source.source == :git
        tarball_index(source.remote[GIT_REMOTE, :repo], source.revision)
      else
        cached(unit.key) { GemIndex.scan(GemIndex.gem_entries(StringIO.new(@fetcher.gem_file("#{source.name}-#{source.version}")))) }
      end
    end

    def tarball_index(repo, sha) = cached("github/#{repo}/#{sha}") { GemIndex.scan(GemIndex.tarball_entries(StringIO.new(@fetcher.tarball(repo, sha)))) }

    def cached(key)
      stored = @lock.synchronize { @loaded[key] }
      raise stored if stored.is_a?(FetchError)
      return stored if stored

      result = begin
        read(key) || write(key, build(key) { yield })
      rescue FetchError => e
        e
      end
      @lock.synchronize { @loaded[key] = result }
      raise result if result.is_a?(FetchError)

      result
    end

    def build(key)
      yield
    rescue Zlib::Error, Gem::Package::Error, EOFError => e
      raise FetchError, "#{key}: unreadable archive (#{e.message})"
    end

    def read(key)
      index = JSON.parse(File.read(File.join(@cache_dir, "#{key}.json")))
      index if index.is_a?(Hash) && index['defs'].is_a?(Hash) && index['blobs'].is_a?(Hash)
    rescue Errno::ENOENT, JSON::ParserError
      nil
    end

    def write(key, index)
      path = File.join(@cache_dir, "#{key}.json")
      FileUtils.mkdir_p(File.dirname(path))
      temporary = "#{path}.#{Process.pid}.#{Thread.current.object_id}.tmp"
      File.write(temporary, JSON.generate(index))
      File.rename(temporary, path)
      index
    end
  end
end

require 'json'
require 'net/http'
require 'openssl'
require 'uri'
require_relative 'config'

module GenerateReviewArtifact
  class Site
    class Error < StandardError
      attr_reader :code, :status, :current

      def initialize(code, message, status: nil, current: nil)
        super(message)
        @code = code
        @status = status
        @current = current
      end
    end

    class Unreachable < StandardError; end

    def initialize(base = Config.value('site_url', 'REVIEW_SITE_URL'), page_base: Config.value('page_url', 'REVIEW_SITE_PAGE_URL'), starter: nil)
      @configured = base&.to_s&.chomp('/')
      @configured_page = page_base&.to_s&.chomp('/')
      @starter = starter || lambda {
        require_relative 'serve'
        Serve.new.ensure_running
      }
    end

    def base = @base ||= (@configured || @starter.call)

    def page_base = @page_base ||= (@configured_page || base)

    def page?(key)
      request(:get, "/api/#{key}/page")
      true
    rescue Error => e
      raise unless e.code == 'not_found'

      false
    end

    def put_page(key, files, replace: false)
      request(:put, "/api/#{key}/page", { 'files' => files, 'replace' => replace })
    end

    def docs(key, collection = nil)
      query = collection ? "?collection=#{URI.encode_www_form_component(collection)}" : ''
      request(:get, "/api/#{key}/docs#{query}")['docs']
    end

    def doc(key, collection, id)
      request(:get, "/api/#{key}/doc/#{collection}/#{id}")
    rescue Error => e
      raise unless e.code == 'not_found'

      nil
    end

    def file(key, path)
      uri = URI("#{base}/r/#{key}/#{path}")
      res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 10, read_timeout: 60) { it.get(uri) }
      return res.body.force_encoding(Encoding::UTF_8) if res.is_a?(Net::HTTPSuccess)
      return nil if res.code == '404'

      raise Error.new("http_#{res.code}", "HTTP #{res.code} for #{uri.path}", status: res.code.to_i)
    rescue SystemCallError, SocketError, Timeout::Error, IOError, OpenSSL::SSL::SSLError => e
      raise Unreachable, "#{base}: #{e.message}"
    end

    def settings_doc = request(:get, '/api/settings')

    def settings = settings_doc.fetch('settings')

    def put_settings(settings, if_version)
      request(:put, '/api/settings', { 'settings' => settings, 'if_version' => if_version })
    end

    def write(key, ops)
      request(:post, "/api/#{key}/write", { 'ops' => ops })
    end

    private

    def request(verb, path, body = nil)
      uri = URI("#{base}#{path}")
      klass = { get: Net::HTTP::Get, put: Net::HTTP::Put, post: Net::HTTP::Post }.fetch(verb)
      req = klass.new(uri)
      if body
        req['Content-Type'] = 'application/json'
        req['X-Review-Site'] = '1'
        req.body = JSON.generate(body)
      end
      res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 10, read_timeout: 60) { it.request(req) }
      parsed = res.body.to_s.empty? ? {} : JSON.parse(res.body)
      return parsed if res.is_a?(Net::HTTPSuccess)

      error = parsed['error'] || {}
      raise Error.new(error['code'] || "http_#{res.code}", error['message'] || "HTTP #{res.code}", status: res.code.to_i, current: error['current'])
    rescue SystemCallError, SocketError, Timeout::Error, IOError, JSON::ParserError, OpenSSL::SSL::SSLError => e
      raise Unreachable, "#{base}: #{e.message}"
    end
  end
end

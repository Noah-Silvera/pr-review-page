require 'json'
require 'fileutils'
require 'tmpdir'
require_relative 'config'
require_relative 'commands'

module GenerateReviewArtifact
  # `config show|set|unset`: reads and writes the keys of the config file, so a person (or Claude
  # on their behalf) never edits the JSON by hand. Only the key asked for changes.
  module ConfigCommand
    Refused = Commands::Refused

    KEYS = {
      'site_url' => { env: 'REVIEW_SITE_URL', kind: :url, about: 'address of an existing review server; unset = start one on 127.0.0.1 when needed' },
      'page_url' => { env: 'REVIEW_SITE_PAGE_URL', kind: :url, about: 'address printed in links when it differs from site_url' },
      'server_bin' => { env: 'REVIEW_SITE_BIN', kind: :file, about: 'a local server binary; unset = download the pinned release' },
      'terms_file' => { env: 'GENERATE_REVIEW_ARTIFACT_LOCAL_TERMS', kind: :file, about: 'terms that must not appear in a comment, one per line; unset = no check' },
      'extensions' => { env: 'REVIEW_PAGE_EXTENSIONS', kind: :files, about: 'Ruby files that add verbs or a repro publisher; unset = none' }
    }.freeze
    USAGE = 'config show | config set <key> <value> | config unset <key>   (keys: site_url page_url server_bin terms_file extensions; extensions takes several paths)'.freeze

    module_function

    def run(arguments)
      verb, key, *values = arguments
      case verb
      when 'show' then raise Refused, USAGE unless key.nil?
      when 'set' then raise Refused, USAGE if key.nil? || values.empty?
      when 'unset' then raise Refused, USAGE if key.nil? || !values.empty?
      else raise Refused, USAGE
      end
      raise Refused, "unknown key #{key.inspect}. #{USAGE}" if key && !KEYS.key?(key)

      send("do_#{verb}", key, values)
    end

    def do_show(_key, _values)
      file = Config.values
      KEYS.each do |name, spec|
        from = if ENV[spec[:env]] then "environment #{spec[:env]}" elsif file.key?(name) then 'config file' else 'default' end
        value = ENV[spec[:env]] || file[name]
        puts "#{name}: #{value.nil? ? '(not set)' : JSON.generate(value)} [#{from}] #{spec[:about]}"
      end
      puts "config file: #{Config.path}"
    end

    def do_set(key, values)
      kind = KEYS.fetch(key)[:kind]
      raise Refused, "#{key} takes one value" if kind != :files && values.size != 1

      value = kind == :files ? values.map { File.expand_path(it) } : check(key, kind, values.first)
      write(Config.values.merge(key => value))
      puts "#{key} set to #{JSON.generate(value)}"
    end

    def do_unset(key, _values)
      current = Config.values
      unless current.key?(key)
        puts "#{key} was not set"
        return
      end
      write(current.except(key))
      puts "#{key} removed"
    end

    def check(key, kind, value)
      case kind
      when :url
        raise Refused, "#{key} must start with http:// or https://" unless value.match?(%r{\Ahttps?://[^\s/]+})

        value.chomp('/')
      when :file
        path = File.expand_path(value)
        raise Refused, "#{key}: #{path} is not a file" unless File.file?(path)

        path
      end
    end

    def write(hash)
      path = Config.path
      FileUtils.mkdir_p(File.dirname(path))
      Dir.mktmpdir('config', File.dirname(path)) do |tmp|
        file = File.join(tmp, 'config.json')
        File.write(file, "#{JSON.pretty_generate(hash)}\n")
        File.rename(file, path)
      end
    end
  end
end

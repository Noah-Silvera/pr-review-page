require_relative 'config'

module GenerateReviewArtifact
  class ReproPublisherError < StandardError; end

  class ExtensionError < StandardError; end

  # What an extension can change. An extension is a Ruby file named in the config file
  # (`extensions`, a list of paths) or in REVIEW_PAGE_EXTENSIONS (paths separated by the
  # platform path separator). It is required once at startup and registers through here:
  #
  #   GenerateReviewArtifact::Registry.register_verb('mine', usage: 'mine --flag X') do |arguments, site:, github_for:|
  #     ...
  #   end
  #   GenerateReviewArtifact::Registry.repro_publisher = publisher
  #
  # A verb gets the arguments after its name, unparsed, the Site, and a lambda that returns a
  # GitHub client for "owner/repo". It prints its own output and may raise Commands::Refused
  # (exit 1) or Site::Unreachable (exit 3). A repro publisher answers `preview(number, finding)`
  # and `publish(number, finding, sha)` with a Hash and raises ReproPublisherError to refuse. It also
  # answers `run_name(label, removal:)`, the text a comment shows for a run, and
  # `site_record(record, repo_url:)`, the record as the page should store it.
  module Registry
    Verb = Struct.new(:name, :usage, :handler)

    CORE_VERBS = %w[build publish sync threads answer serve settings findings config repro reproduction review round checkout hook].freeze

    class << self
      attr_accessor :repro_publisher

      def verbs = (@verbs ||= {})

      def register_verb(name, usage:, &handler)
        name = name.to_s
        raise ExtensionError, "#{name} is a built-in verb" if CORE_VERBS.include?(name)
        raise ExtensionError, "verb #{name} is already registered" if verbs.key?(name)
        raise ExtensionError, "verb #{name} needs a block" unless handler

        verbs[name] = Verb.new(name, usage, handler)
      end

      def paths
        env = ENV['REVIEW_PAGE_EXTENSIONS']
        list = env ? env.split(File::PATH_SEPARATOR) : Array(Config.values['extensions'])
        list.map { File.expand_path(it) }
      end

      def load_extensions(list = paths)
        list.each do |path|
          raise ExtensionError, "extension #{path} does not exist" unless File.file?(path)

          begin
            require path
          rescue ExtensionError
            raise
          rescue ScriptError, StandardError => e
            raise ExtensionError, "extension #{path} failed to load: #{e.class}: #{e.message}"
          end
        end
      end

      def usage_lines = verbs.values.map(&:usage)

      def reset!
        @verbs = {}
        @repro_publisher = nil
      end
    end
  end
end

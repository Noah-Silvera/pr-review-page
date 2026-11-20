require 'digest'
require 'rubygems/package'
require 'stringio'
require 'zlib'

module GenerateReviewArtifact
  module GemIndex
    DEFINITION = /^([ \t]*)(class|module)\s+(::)?([A-Z]\w*(?:::[A-Z]\w*)*)/
    ASSIGNMENT = /^([ \t]*)([A-Z][A-Z0-9_]*)\s*=(?![=~])/
    SCANNED = %r{(?:\A|/)(?:lib|app)/}
    EXCLUDED = %w[spec test sandbox ..].freeze

    module_function

    def scan(entries)
      defs = {}
      blobs = {}
      entries.each do |path, content|
        next unless scannable?(path)

        found = definitions(content)
        next if found.empty?

        found.each { |name, line| (defs[name] ||= []) << [path, line] }
        blobs[path] = blob_sha(content)
      end
      { 'defs' => defs, 'blobs' => blobs }
    end

    def scannable?(path) = path.end_with?('.rb') && !path.start_with?('/') && path.match?(SCANNED) && (path.split('/') & EXCLUDED).empty?

    def definitions(content)
      stack = []
      content.dup.force_encoding(Encoding::UTF_8).scrub.each_line.with_index(1).filter_map do |line, number|
        if (match = line.match(DEFINITION))
          pop(stack, match[1].size)
          full = match[3] ? match[4] : qualified(stack, match[4])
          stack << [match[1].size, full]
          [full, number]
        elsif (match = line.match(ASSIGNMENT))
          pop(stack, match[1].size)
          [qualified(stack, match[2]), number]
        end
      end
    end

    def pop(stack, indent)
      stack.pop while stack.last && stack.last.first >= indent
    end

    def qualified(stack, name) = stack.empty? ? name : "#{stack.last.last}::#{name}"

    def blob_sha(content)
      bytes = content.b
      Digest::SHA1.hexdigest("blob #{bytes.bytesize}\0#{bytes}")
    end

    def gem_entries(io, &)
      return enum_for(__method__, io) unless block_given?

      Gem::Package::TarReader.new(io).each do |outer|
        next unless outer.file? && outer.full_name == 'data.tar.gz'

        tar_entries(Zlib::GzipReader.new(StringIO.new(outer.read)), false, &)
      end
    end

    def tarball_entries(io, &)
      return enum_for(__method__, io) unless block_given?

      tar_entries(Zlib::GzipReader.new(io), true, &)
    end

    def tar_entries(io, strip)
      Gem::Package::TarReader.new(io).each do |entry|
        next unless entry.file?

        name = entry.full_name.dup.force_encoding(Encoding::UTF_8)
        path = strip ? name.split('/', 2)[1] : name
        yield [path, entry.read] if path&.valid_encoding? && scannable?(path)
      end
    end
  end
end

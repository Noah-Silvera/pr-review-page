module GenerateReviewArtifact
  module GemSources
    Source = Struct.new(:name, :version, :source, :remote, :revision)

    RUBYGEMS = 'https://rubygems.org'
    SECTION = /\A[A-Z][A-Z ]*\z/
    SPEC = /\A {4}(?<name>\S+) \((?<version>.+)\)\z/

    module_function

    def parse(lockfile_text)
      sections = []
      specs = false
      lockfile_text.to_s.each_line(chomp: true) do |line|
        if line.match?(SECTION)
          sections << { type: line, remote: nil, revision: nil, specs: [] }
          specs = false
        elsif sections.empty?
          next
        elsif line == '  specs:'
          specs = true
        elsif specs && (spec = line.match(SPEC))
          sections.last[:specs] << spec
        elsif (field = line.match(/\A {2}(?<key>remote|revision): (?<value>.+)\z/))
          sections.last[field[:key].to_sym] ||= field[:value]
        end
      end
      sections.flat_map { |section| from(section) }
    end

    def from(section)
      kind = case section[:type]
             when 'GIT' then :git
             when 'GEM' then section[:remote]&.chomp('/') == RUBYGEMS ? :rubygems : :private
             end
      return [] unless kind

      section[:specs].map { Source.new(it[:name], it[:version], kind, section[:remote], kind == :git ? section[:revision] : nil) }
    end
  end
end

require 'json'

module GenerateReviewArtifact
  class Relations
    CONSTANT = /[A-Z][A-Za-z0-9]*(?:::[A-Z][A-Za-z0-9]*)*/
    DEFINITION = /\A(\s*)(class|module)\s+(#{CONSTANT})/
    ASSOCIATION = /\b(?:has_many|has_one|belongs_to|has_and_belongs_to_many)\s+:(\w+)/
    CLASS_NAME = /class_name:\s*['"]([\w:]+)['"]/
    FACTORY = /\A\s*factory\s+:(\w+)/
    FACTORY_CLASS = /class:\s*(?:['"]([\w:]+)['"]|(#{CONSTANT}))/
    METHOD = /\A\s*def\s+(?:self\.)?([a-z_]\w*[?!]?)/
    PARTIAL = /\brender\s*\(?\s*(?:partial:\s*)?['"]([\w\/.-]+)['"]/
    STIMULUS = [/data-controller=["']([^"']+)["']/, /controller:\s*["']([^"']+)["']/].freeze
    ROUTE = /\A\s*resources?\s+:(\w+)/
    TRANSLATION = %r{(?<![\w.:@])(?:I18n\.)?t[\s(]\s*['"]([^'"\s]+)['"]}
    BLOCK_SCALAR = /:\s+[|>][-+0-9]*\s*(?:#.*)?\z/
    YAML_KEY = /\A(\s*)([\w.-]+|"[^"]+"|'[^']+'):/
    IMPORT = /(?:\bfrom\s+|\bimport\s+|\brequire\(\s*)['"](\.\.?\/[^'"]+)['"]/
    ERB_TAG = /<%(?!%)[-=]?(.*?)(?:-?%>|\z)/
    NAMED_DEFINER = /\A\s*(?:has_many|has_one|belongs_to|has_and_belongs_to_many|scope)\s+:(\w+)/
    LISTED_DEFINER = /\A\s*(?:attr_(?:reader|writer|accessor)|delegate)\s+(.*)/
    BLOCK_PARAMS = /(?:\bdo|\{)\s*\|([^|]*)\|/
    METHOD_TOKEN = /(?<![\w:@])\.?[a-z_]\w*[?!]?/
    LITERAL = /('(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*")|(['"].*)|#.*/
    CODE = /\.(?:rb|erb|rake|jbuilder)\z/
    Definition = Struct.new(:path, :line, :full, :last)

    def self.edges(review_data) = new(review_data).edges

    def self.sourced(data, cache, previous)
      head = data.dig('pr', 'head_sha')
      if cache.is_a?(Hash) && [2, 3, 4].include?(cache['version']) && cache['source'] == 'xref' && cache['head_sha'] == head && cache['merge_base'] == data.dig('pr', 'merge_base')
        return [with_regex(cache['edges'], data), cache.slice('head_sha', 'built_at', 'plugins', 'walk_errors', 'outside', 'js', 'gems', 'gaps').merge('source' => 'xref')]
      end
      kept = previous&.dig('relations_source')
      return [previous['relations'], kept] if kept&.dig('source') == 'xref' && previous.dig('pr', 'head_sha') == head

      [[], { 'source' => 'none', 'reason' => fallback_reason(cache, head) }]
    end

    def self.with_outside_files(data, state_dir)
      names = data.dig('relations_source', 'outside')
      return [data, {}] unless names.is_a?(Hash) && names.any?

      files = names.values.uniq.filter_map do |name|
        next unless name.to_s.match?(/\Arel-[0-9a-f]{16}\.txt\z/)

        [name, File.read(File.join(state_dir, 'related-files', name), encoding: 'UTF-8').scrub]
      rescue SystemCallError
        nil
      end.to_h
      kept = names.select { |_path, name| files.key?(name) }
      [data.merge('relations_source' => data['relations_source'].merge('outside' => kept)), files]
    end

    def self.with_regex(cached, data)
      known = cached.reject { it['to']['gem'] }.to_set { [it['from']['path'], it['to']['path'], it['kind']] }
      extra = edges(data).reject { known.include?([it['from']['path'], it['to']['path'], it['kind']]) }.map { it.merge('sure' => false, 'basis' => 'regex') }
      (cached + extra).sort_by { [it['from']['path'], it['to']['path'], it['kind']] }
    end

    def self.fallback_reason(cache, head)
      return 'review-page relations was not run for this review' unless cache.is_a?(Hash)
      return 'relations.json was written by an older review-page: run relations again with --force' unless [2, 3, 4].include?(cache['version'])
      return cache['reason'] if cache['source'] == 'failed' && cache['head_sha'] == head

      "relations.json is for #{cache['head_sha'].to_s[0, 8]}, the page is at #{head.to_s[0, 8]}"
    end

    def self.read_cache(state)
      JSON.parse(File.read(File.join(state.dir, 'relations.json')))
    rescue Errno::ENOENT, Errno::ENOTDIR, JSON::ParserError
      nil
    end

    def initialize(review_data)
      blobs = review_data['blobs'] || {}
      @texts = Array(review_data.dig('head', 'files')).filter_map do |file|
        text = file['blob'] && blobs[file['blob']]
        [file['path'], text] if text
      end.to_h
      @lines = @texts.transform_values { it.lines.map(&:chomp) }
      @found = {}
      @code = {}
    end

    def edges
      constants
      factories
      methods_used
      controllers
      views
      components
      stimulus
      routes
      translations
      specs
      imports
      @found.values.sort_by { [it['from']['path'], it['to']['path'], it['kind']] }
    end

    private

    def paths = @texts.keys

    def ruby_paths = paths.select { it.end_with?('.rb') }

    def each_line(path)
      @lines[path].each_with_index { |text, index| yield text, index + 1 }
    end

    def each_code_line(path)
      code = (@code[path] ||= @lines[path].map { code_of(path, it) })
      each_line(path) { |text, number| yield text, code[number - 1], number }
    end

    def code_of(path, text)
      ruby = path.end_with?('.erb') ? text.scan(ERB_TAG).flatten.reject { it.start_with?('#') }.join(' ; ') : text
      blank_literals(ruby)
    end

    def blank_literals(text)
      return text unless text.match?(/['"#]/)
      return text.gsub(LITERAL) { literal_gap(Regexp.last_match) } unless text.include?('#{')

      out = +''
      modes = [:code]
      index = 0
      while index < text.length
        char = text[index]
        mode = modes.last
        if mode == :sq || mode == :dq
          if char == '\\'
            out << '  '
            index += 1
          elsif char == (mode == :sq ? "'" : '"')
            modes.pop
            out << char
          elsif mode == :dq && char == '#' && text[index + 1] == '{'
            modes << 1
            out << '#{'
            index += 1
          else
            out << ' '
          end
        elsif char == '#' && text[index + 1] != '{'
          break
        else
          if char == "'" || char == '"'
            modes << (char == "'" ? :sq : :dq)
          elsif mode.is_a?(Integer)
            depth = mode + (char == '{' ? 1 : char == '}' ? -1 : 0)
            depth.zero? ? modes.pop : modes[-1] = depth
          end
          out << char
        end
        index += 1
      end
      out
    end

    def literal_gap(match)
      if match[1]
        "#{match[1][0]}#{' ' * (match[1].length - 2)}#{match[1][0]}"
      elsif match[2]
        "#{match[2][0]}#{' ' * (match[2].length - 1)}"
      else
        ''
      end
    end

    def add(from, line, to, to_line, kind, why, sure: true)
      return if from == to

      key = [from, to, kind]
      if (edge = @found[key])
        edge['count'] += 1 if line
        return
      end
      shown = why.strip
      shown = "#{shown[0, 120]}…" if shown.length > 120
      @found[key] = { 'from' => { 'path' => from, 'line' => line }, 'to' => { 'path' => to, 'line' => to_line },
                      'kind' => kind, 'why' => shown, 'sure' => sure, 'count' => 1 }
    end

    def definitions
      @definitions ||= ruby_paths.flat_map do |path|
        stack = []
        @lines[path].each_with_index.filter_map do |text, index|
          match = DEFINITION.match(text) or next
          indent = match[1].length
          stack.pop while stack.any? && stack.last[0] >= indent
          full = [*stack.map(&:last), match[3]].join('::')
          stack << [indent, match[3]]
          Definition.new(path, index + 1, full, match[3].split('::').last)
        end
      end
    end

    def by_full = @by_full ||= definitions.group_by(&:full)

    def targets = @targets ||= by_full.values.select { it.map(&:path).uniq.size == 1 }.map(&:first)

    def by_unique_full = @by_unique_full ||= targets.to_h { [it.full, it] }

    def by_last = @by_last ||= targets.group_by(&:last)

    def by_normal = @by_normal ||= targets.group_by { it.last.downcase }

    def class_named(name)
      return by_unique_full[name] || single(targets.select { it.full.end_with?("::#{name}") }) if name.include?('::')

      by_unique_full[name] || single(by_last[name])
    end

    def class_for(association)
      singulars(association).each do |candidate|
        found = single(by_normal[candidate.delete('_').downcase])
        return found if found
      end
      nil
    end

    def single(list) = list&.size == 1 ? list.first : nil

    def singulars(name)
      [(name.sub(/ies\z/, 'y') if name.end_with?('ies')), (name.delete_suffix('es') if name.end_with?('es')),
       (name.delete_suffix('s') if name.end_with?('s')), name].compact.uniq
    end

    def association_target(text)
      match = ASSOCIATION.match(text) or return
      named = CLASS_NAME.match(text)
      named ? class_named(named[1]) : class_for(match[1])
    end

    def constants
      ruby_paths.each do |path|
        each_line(path) do |text, number|
          if (target = association_target(text))
            add(path, number, target.path, target.line, 'association', text)
          end
        end
      end
      return if definitions.empty?

      paths.grep(CODE).each do |path|
        each_code_line(path) do |text, code, number|
          skip = association_target(text)&.path
          scanned = DEFINITION.match?(code) ? code.partition('<').last : code
          scanned.scan(CONSTANT).uniq.each do |token|
            target = class_named(token)
            next if target.nil? || target.path == skip || (target.path == path && target.line == number)

            add(path, number, target.path, target.line, 'constant', text)
          end
        end
      end
    end

    def factories
      paths.grep(%r{\Aspec/factories/.*\.rb\z}).each do |path|
        each_line(path) do |text, number|
          match = FACTORY.match(text) or next
          named = FACTORY_CLASS.match(text)
          target = named ? class_named(named[1] || named[2]) : class_for(match[1])
          add(path, number, target.path, target.line, 'factory', text) if target
        end
      end
    end

    def defined_names(text)
      names = [METHOD.match(text)&.[](1), NAMED_DEFINER.match(text)&.[](1)]
      listed = LISTED_DEFINER.match(text)&.[](1)
      names.concat(listed.partition(/\bto:/).first.scan(/:(\w+)/).flatten) if listed
      names.compact.select { it.length >= 5 && (it.include?('_') || it.end_with?('?', '!')) }
    end

    def called_names(code)
      params = code.enum_for(:scan, BLOCK_PARAMS).map { Regexp.last_match.then { [it.begin(1), it.end(1)] } }
      code.enum_for(:scan, METHOD_TOKEN).filter_map do
        found = Regexp.last_match
        after = found.post_match
        next if after.match?(/\A\s*=(?![=~>])/) || after.match?(/\A:(?!:)/)
        next if params.any? { |from, to| from <= found.begin(0) && found.end(0) <= to }

        found[0].delete_prefix('.')
      end.uniq
    end

    def methods_used
      owners = Hash.new { |hash, name| hash[name] = {} }
      ruby_paths.each do |path|
        each_code_line(path) do |_, code, number|
          defined_names(code).each { owners[it][path] ||= number }
        end
      end
      methods = owners.select { |_, where| where.size == 1 }
      return if methods.empty?

      paths.grep(/\.(?:rb|erb)\z/).each do |path|
        each_code_line(path) do |text, code, number|
          called_names(code).each do |name|
            next unless methods.key?(name)

            owner, line = methods[name].first
            next if owner == path || code.match?(/\bdef\s+(?:self\.)?#{Regexp.escape(name)}(?![\w?!])/)

            add(path, number, owner, line, 'method', text, sure: false)
          end
        end
      end
    end

    def controllers
      paths.each do |path|
        match = %r{\Aapp/controllers/(.*/)?(\w+)_controller\.rb\z}.match(path) or next
        prefix = "app/views/#{match[1]}#{match[2]}/"
        paths.select { it.start_with?(prefix) }.each { add(path, nil, it, nil, 'renders', "views of #{match[2]}") }
      end
    end

    def views
      paths.select { it.start_with?('app/views/') || it.match?(%r{\Aapp/components/.*\.erb\z}) }.each do |path|
        each_line(path) do |text, number|
          text.scan(PARTIAL).flatten.each do |name|
            dir = name.include?('/') ? "app/views/#{File.dirname(name)}" : File.dirname(path)
            prefix = "#{dir}/_#{File.basename(name)}."
            target = paths.sort.find { it.start_with?(prefix) }
            add(path, number, target, nil, 'partial', text) if target
          end
        end
      end
    end

    def components
      ruby_paths.grep(/_component\.rb\z/).each do |path|
        prefix = "#{path.delete_suffix('.rb')}.html."
        paths.select { it.start_with?(prefix) }.each { add(path, nil, it, nil, 'template', 'component template') }
      end
    end

    def stimulus
      paths.grep(/\.(?:erb|rb)\z/).each do |path|
        each_line(path) do |text, number|
          STIMULUS.flat_map { text.scan(it).flatten }.flat_map(&:split).uniq.each do |id|
            next unless id.match?(/\A[\w-]+\z/)

            base = "app/javascript/controllers/#{id.gsub('--', '/').tr('-', '_')}_controller"
            target = %w[.js .ts].map { base + it }.find { @texts.key?(it) }
            add(path, number, target, nil, 'stimulus', text) if target
          end
        end
      end
    end

    def routes
      controllers = paths.grep(%r{\Aapp/controllers/.*_controller\.rb\z})
      paths.grep(%r{\A(?:config/routes\.rb|config/routes/.*\.rb)\z}).each do |path|
        each_line(path) do |text, number|
          name = ROUTE.match(text)&.[](1) or next
          wanted = [name, "#{name}s", plural(name)]
          hits = controllers.select { wanted.include?(File.basename(it, '_controller.rb')) }
          add(path, number, hits.first, nil, 'route', text) if hits.size == 1
        end
      end
    end

    def plural(name)
      return name.sub(/y\z/, 'ies') if name.end_with?('y')

      name.match?(/(?:s|x|ch|sh)\z/) ? "#{name}es" : "#{name}s"
    end

    def translation_keys
      @translation_keys ||= paths.grep(%r{\Aconfig/locales/.*\.yml\z}).each_with_object({}) do |path, keys|
        stack = []
        scalar = nil
        each_line(path) do |text, number|
          indent = text[/\A */].length
          next if scalar && (text.strip.empty? || indent > scalar)

          scalar = nil
          match = YAML_KEY.match(text) or next
          next if text.lstrip.start_with?('#')

          scalar = indent if text.match?(BLOCK_SCALAR)
          stack.pop while stack.any? && stack.last[0] >= indent
          stack << [indent, match[2].delete_prefix('"').delete_suffix('"').delete_prefix("'").delete_suffix("'")]
          keys[stack.drop(1).map(&:last).join('.')] ||= [path, number] if stack.size > 1
        end
      end
    end

    def translations
      return if translation_keys.empty?

      paths.grep(CODE).each do |path|
        each_line(path) do |text, number|
          text.scan(TRANSLATION).flatten.each do |key|
            full = key.start_with?('.') ? lazy_scope(path)&.+(key) : key
            target, line = translation_keys[full]
            add(path, number, target, line, 'i18n', text) if target
          end
        end
      end
    end

    def lazy_scope(path)
      match = %r{\Aapp/views/(.+)/([^/]+)\z}.match(path) or return
      "#{match[1].tr('/', '.')}.#{match[2].split('.').first.delete_prefix('_')}"
    end

    def specs
      paths.grep(%r{\Aspec/(\w+)/(.+)_spec\.rb\z}).each do |path|
        match = %r{\Aspec/(\w+)/(.+)_spec\.rb\z}.match(path)
        rest = match[2]
        hits = paths.select { !it.start_with?('spec/') && it.end_with?("/#{rest}.rb") }
        hits = paths.select { it == "app/controllers/#{rest}_controller.rb" } if hits.empty? && %w[requests controllers].include?(match[1])
        add(path, nil, hits.first, nil, 'tests', "spec for #{File.basename(hits.first)}") if hits.size == 1
      end
    end

    def imports
      paths.grep(/\.(?:js|ts)\z/).each do |path|
        each_line(path) do |text, number|
          text.scan(IMPORT).flatten.each do |spec|
            base = resolve(File.dirname(path), spec)
            target = [base, "#{base}.js", "#{base}.ts", "#{base}/index.js", "#{base}/index.ts"].find { @texts.key?(it) }
            add(path, number, target, nil, 'import', text) if target
          end
        end
      end
    end

    def resolve(dir, spec)
      parts = []
      "#{dir}/#{spec}".split('/').each do |part|
        next if part == '.' || part.empty?

        part == '..' ? parts.pop : parts << part
      end
      parts.join('/')
    end
  end
end

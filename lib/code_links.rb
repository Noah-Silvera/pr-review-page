require 'erb'
require 'open3'
require_relative 'commands'

module GenerateReviewArtifact
  class CodeLinks
    Refused = Commands::Refused

    Ref = Struct.new(:kind, :name, :first, :last, :tail)

    COMMON_EXTENSIONS = %w[rb erb js jsx ts tsx mjs cjs json yml yaml rake md scss css html haml slim sql sh lock toml gemspec ru txt csv svg].freeze
    CONSTANT_SPAN = /\A(::)?[A-Z][A-Za-z0-9]*(::[A-Z][A-Za-z0-9]*)*\z/
    COLON_LINES = ':(?<l1>\d+)(?:-(?<l2>\d+))?'.freeze
    FILE = '(?<pfile>(?:[\w@.-]+/)*\.?[\w-]+(?:\.[\w-]+)*\.(?<ext>[A-Za-z][A-Za-z0-9]*)(?![\w-]))'.freeze
    LINES_WORD = ->(a, b) { "[ ]+lines?[ ]+(?<#{a}>\\d+)(?:[ ]*(?:-|–|to)[ ]*(?<#{b}>\\d+))?" }
    SHORT_COLON = '(?<![\w/.)])(?<sext>\.[A-Za-z][A-Za-z0-9]*(?:\.[A-Za-z][A-Za-z0-9]*)*)?:(?<s1>\d+)(?:-(?<s2>\d+))?(?!\w)'.freeze
    SHORT_WORD = '(?<!\w)(?:(?<tpl>[Tt]emplate)[ ]+)?(?i:lines?)[ ]+(?<w1>\d+)(?:[ ]*(?:-|–|to)[ ]*(?<w2>\d+))?(?!\w)'.freeze
    SHORT_SPAN = /\A(?:#{SHORT_COLON}|#{SHORT_WORD})\z/
    TEMPLATE_PATH = %r{(?:\A|/)app/views/|\.(?:erb|haml|slim)\z}
    SPAN_PATH = /\A#{FILE}(?:#{COLON_LINES}|#{LINES_WORD.call('m1', 'm2')})?\z/
    SCAN = %r{
      (?<skip>!?\[[^\]\n]*\]\([^)\n]*\)|https?://\S+)
      |(?<span>`[^`\n]+`)(?<tail>#{LINES_WORD.call('t1', 't2')})?
      |(?<![\w/.@-])#{FILE}(?:#{COLON_LINES}|#{LINES_WORD.call('m1', 'm2')})?
      |(?<![\w])(?<const>[A-Z]\w*(?:::[A-Z]\w*)+)(?!\w)
      |#{SHORT_COLON}
      |#{SHORT_WORD}
    }x
    FENCE_OPEN = /\A {0,3}(`{3,}(?=[^`]*\z)|~{3,})/
    SENTENCE_END = /[.!?](?=\s|\z)/
    COMMIT_TOKEN = /(?<!\w)(?<hex>\h{7,40})(?<parent>\^)?(?!\w)/
    IDENTIFIER = /[A-Za-z_$][\w$]*/
    IDENTIFIER_STOPLIST = %w[this self return true false null nil undefined const let var def end await async new function class module].freeze

    def initialize(git_dir:, repo:, head:, base:, main: nil, check: nil, gems: nil)
      raise Refused, "no git directory at #{git_dir}" unless File.directory?(git_dir)

      @git_dir = git_dir
      @repo = repo
      @head = commit(head, 'head')
      @base = commit(base, 'base')
      @main = main && commit(main, 'main')
      @blobs = {}
      @resolved = {}
      @trees = {}
      @commits = {}
      @parents = {}
      @check = check
      @gems = gems
      @checked = {}
      @located = {}
    end

    def rewrite(text, at: nil, file: nil)
      @at = at ? @commits[at] ||= commit(at, 'commit') : @head
      @file = file
      @named = []
      links = []
      unlinked = []
      fence = nil
      lines = text.to_s.lines.map do |line|
        @named = [] if line.strip.empty?
        if fence
          fence = nil if line.match?(/\A {0,3}#{Regexp.escape(fence[0])}{#{fence.size},}[ \t]*\r?\n?\z/)
          line
        elsif (opened = line[FENCE_OPEN, 1])
          fence = opened
          line
        else
          scan(line, links, unlinked)
        end
      end
      { 'text' => lines.join, 'links' => links, 'unlinked' => unlinked }
    end

    private

    def scan(line, links, unlinked)
      line.gsub(SCAN) do
        match = Regexp.last_match
        ref = reference(match)
        note_named(match, ref)
        next match[0] unless ref

        original = ref.tail ? match[0] : match[0].delete_suffix(match[:tail].to_s)
        sentence = sentence_at(line, match.begin(0), match.end(0))
        url, reason = ref.kind == :short ? resolve_short(ref, sentence) : resolve(ref, sentence)
        if url
          links << { 'ref' => original, 'url' => url }
          "[#{original}](#{url})#{match[0][original.size..]}"
        else
          unlinked << { 'ref' => original, 'reason' => reason }
          match[0]
        end
      end
    end

    def reference(match)
      if match[:skip]
        nil
      elsif match[:span]
        span_reference(match)
      elsif match[:pfile]
        return colon_short(match[:pfile], match[:l1], match[:l2]) if match[:l1] && match[:pfile].match?(/\A\.[^\/]*\z/)

        path_reference(match[:pfile], match[:ext], match[:l1] || match[:m1], match[:l2] || match[:m2])
      elsif match[:s1] || match[:w1]
        short_reference(match)
      else
        Ref.new(:constant, match[:const])
      end
    end

    def span_reference(match)
      content = match[:span][1..-2].strip
      if content.match?(CONSTANT_SPAN)
        Ref.new(:constant, content.delete_prefix('::'))
      elsif (short = content.match(SHORT_SPAN))
        short_reference(short)
      elsif (inner = content.match(SPAN_PATH))
        first = inner[:l1] || inner[:m1]
        last = inner[:l2] || inner[:m2]
        tail = first.nil? && !match[:tail].nil?
        first, last = match[:t1], match[:t2] if tail
        path_reference(inner[:pfile], inner[:ext], first, last, tail)
      end
    end

    def short_reference(match)
      return colon_short(match[:sext], match[:s1], match[:s2]) if match[:s1]

      Ref.new(:short, (:template if match[:tpl]), match[:w1].to_i, match[:w2]&.to_i)
    end

    def colon_short(ext, first, last)
      return Ref.new(:short, nil, first.to_i, last&.to_i) unless ext
      return unless extensions.include?(ext.split('.').last)

      located(ext).first ? Ref.new(:path, ext, first.to_i, last&.to_i, false) : Ref.new(:short, ext, first.to_i, last&.to_i)
    end

    def note_named(match, ref)
      name = ref.name if ref&.kind == :path
      name ||= link_label_path(match[:skip]) if match[:skip]
      path = name && located(name).first
      return unless path

      @named.delete(path)
      @named << path
    end

    def link_label_path(link)
      label = link[/\A\[([^\]\n]*)\]\(/, 1]&.strip&.delete_prefix('`')&.delete_suffix('`')&.strip
      inner = label&.match(SPAN_PATH)
      inner[:pfile] if inner && extensions.include?(inner[:ext])
    end

    def resolve_short(ref, sentence)
      own = located(@file).first if @file
      candidates = [*@named, own].compact.uniq.select { short_qualifies?(it, ref.name) }
      return [nil, 'no file named'] if candidates.empty?

      words = identifiers(sentence)
      cited = words.empty? ? candidates : candidates.select { cites_word?(it, ref.first, ref.last || ref.first, words) }
      return [nil, 'file unclear'] unless cited.size == 1

      resolve(Ref.new(:path, cited.first, ref.first, ref.last, false), sentence)
    end

    def cites_word?(path, first, last, words)
      [@at, @head, parent_of(@at)].compact.uniq.select { tree(it).key?(path) }.any? { cites?(path, it, first, last, words) }
    end

    def cites?(path, sha, first, last, words) = contents(path, sha).lines[(first - 1)..(last - 1)].to_a.any? { it.match?(word_pattern(words)) }

    def word_pattern(words) = /(?<![\w$])(?:#{words.map { Regexp.escape(it) }.join('|')})(?![\w$])/

    def short_qualifies?(path, filter)
      case filter
      when nil then true
      when :template then path.match?(TEMPLATE_PATH)
      else path.end_with?(filter)
      end
    end

    def located(name) = @located[[@at, name]] ||= find_path(name)

    def path_reference(file, ext, first, last, tail = false)
      return unless extensions.include?(ext)

      Ref.new(:path, file, first&.to_i, last&.to_i, tail)
    end

    def sentence_at(line, from, to)
      ends = line.enum_for(:scan, SENTENCE_END).map { Regexp.last_match.begin(0) }
      start = (ends.select { it < from }.max || -1) + 1
      line[start..(ends.find { it >= to } || line.size - 1)]
    end

    def resolve(ref, sentence)
      @resolved[[@at, *ref.to_a.first(4), (sentence if ref.kind == :path && ref.first)]] ||= begin
        target, reason = ref.kind == :path ? resolve_path(ref, sentence) : resolve_constant(ref)
        case target
        when Hash then permalink(target['repo'], target['sha'], target['path'], target['blob'], target['anchor'])
        when Array then on_github(*target)
        else [nil, reason]
        end
      end
    end

    def on_github(path, anchor)
      sha = @main && main_tree[path] == at_tree[path] ? @main : @at
      permalink(@repo, sha, path, at_tree[path], anchor)
    end

    def permalink(repo, sha, path, blob, anchor)
      key = [repo, sha, path]
      @checked[key] = @check&.call(repo, sha, path, blob) unless @checked.key?(key)
      return [nil, @checked[key]] if @checked[key]

      ["https://github.com/#{repo}/blob/#{sha}/#{path.split('/').map { ERB::Util.url_encode(it) }.join('/')}#{anchor}", nil]
    end

    def resolve_path(ref, sentence)
      path, reason = located(ref.name)
      return [nil, reason] unless path

      first = ref.first
      return [[path, ''], nil] unless first

      last = ref.last || first
      return [nil, 'lines outside the file'] unless first >= 1 && last >= first

      sha = @at
      sha, reason = pick_version(path, first, last, sentence) unless at_tree[path] == tree(@head)[path]
      return [nil, reason] unless sha
      return [nil, 'lines outside the file'] unless last <= line_count(path, sha)

      anchor = first == last ? "#L#{first}" : "#L#{first}-L#{last}"
      return [[path, anchor], nil] if sha == @at

      blob = tree(sha)[path]
      [{ 'repo' => @repo, 'sha' => @main && main_tree[path] == blob ? @main : sha, 'path' => path, 'blob' => blob, 'anchor' => anchor }, nil]
    end

    def pick_version(path, first, last, sentence)
      versions = [@at, @head, parent_of(@at)].compact.uniq.select { tree(it).key?(path) }.group_by { tree(it)[path] }.values
      commits = named_commits(sentence)
      named = versions.select { (it & commits).any? }
      return [named.first.first, nil] if named.size == 1
      return [nil, 'version unclear'] if named.size > 1

      cited = versions.map { cited_lines(path, it.first, first, last) }
      return [@at, nil] if cited.none?(&:nil?) && cited.uniq.size == 1

      words = identifiers(sentence)
      matching = words.empty? ? [] : versions.select { cites?(path, it.first, first, last, words) }
      matching.size == 1 ? [matching.first.first, nil] : [nil, 'version unclear']
    end

    def named_commits(sentence)
      sentence.to_s.scan(COMMIT_TOKEN).filter_map do |hex, parent|
        sha = rev_parse("#{hex}^{commit}")
        parent && sha ? rev_parse("#{sha}^") : sha
      end
    end

    def identifiers(sentence)
      sentence.to_s.scan(/`[^`\n]+`/).filter_map do |span|
        content = span[1..-2].strip
        inner = content.match(SPAN_PATH)
        next if inner && extensions.include?(inner[:ext])

        content.scan(IDENTIFIER).select { it.size >= 3 && !IDENTIFIER_STOPLIST.include?(it) }
      end.flatten.uniq
    end

    def cited_lines(path, sha, first, last)
      lines = contents(path, sha).lines
      lines[(first - 1)..(last - 1)] if lines.size >= last
    end

    def parent_of(sha) = @parents.fetch(sha) { @parents[sha] = rev_parse("#{sha}^") }

    def rev_parse(spec)
      out, _, status = Open3.capture3('git', '--git-dir', @git_dir, 'rev-parse', '--verify', '--quiet', spec)
      status.success? ? out.strip : nil
    end

    def find_path(name)
      return [name, nil] if at_tree.key?(name)

      found = if name.include?('/')
                at_tree.keys.grep(suffix_pattern(name))
              else
                changed = changed_at.select { File.basename(it) == name }
                changed.empty? ? at_tree.keys.select { File.basename(it) == name } : changed
              end
      return [nil, 'not found'] if found.empty?
      return [nil, "ambiguous: #{found.size} candidates"] if found.size > 1

      [found.first, nil]
    end

    def suffix_pattern(name)
      parts = name.split('/').map { it == '...' ? '[^/]+(?:/[^/]+)*' : Regexp.escape(it) }
      %r{(?:\A|/)#{parts.join('/')}\z}
    end

    def resolve_constant(ref)
      segments = ref.name.split('::')
      relative = "#{segments.map { underscore(it) }.join('/')}.rb"
      roots = %r{\A(?:.*/)?(?:lib|app/[^/]+(?:/concerns)?)/#{Regexp.escape(relative)}\z}
      found = at_tree.keys.grep(roots)
      found = at_tree.keys.grep(%r{(?:\A|/)#{Regexp.escape(relative)}\z}) if found.empty?
      if found.empty?
        return [nil, 'not found'] unless @gems && ref.name.include?('::') && at_tree.key?('Gemfile.lock')

        return @gems.resolve(ref.name, contents('Gemfile.lock'))
      end
      return [nil, "ambiguous: #{found.size} candidates"] if found.size > 1

      path = found.first
      definition = /^\s*(class|module)\s+(\S+::)?#{Regexp.escape(segments.last)}\b/
      number = contents(path).lines.index { it.match?(definition) }
      number ? [[path, "#L#{number + 1}"], nil] : [nil, 'no definition']
    end

    def underscore(segment) = segment.gsub(/([A-Z\d]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase

    def line_count(path, sha = @at) = contents(path, sha).lines.size

    def contents(path, sha = @at) = @blobs[tree(sha).fetch(path)] ||= git('cat-file', '-p', tree(sha).fetch(path)).force_encoding(Encoding::UTF_8).scrub

    def extensions = @extensions ||= (COMMON_EXTENSIONS + tree(@head).keys.map { File.extname(it).delete_prefix('.') }).reject(&:empty?).uniq

    def at_tree = tree(@at)

    def main_tree = tree(@main)

    def changed_at = changed.select { at_tree.key?(it) }

    def changed = @changed ||= git('diff', '--name-only', '-z', @base, @head).split("\0")

    def tree(sha)
      @trees[sha] ||= git('ls-tree', '-r', '-z', sha).split("\0").each_with_object({}) do |entry, files|
        info, path = entry.split("\t", 2)
        _, type, blob = info.split(' ')
        files[path.force_encoding(Encoding::UTF_8)] = blob if type == 'blob'
      end
    end

    def commit(sha, label)
      raise Refused, "#{label} must be a commit sha, got #{sha.inspect}" unless sha.to_s.match?(/\A\h{4,64}\z/)

      out, _, status = Open3.capture3('git', '--git-dir', @git_dir, 'rev-parse', '--verify', '--quiet', "#{sha}^{commit}")
      raise Refused, "#{label} commit #{sha} is not in #{@git_dir}" unless status.success?

      out.strip
    end

    def git(*args)
      out, err, status = Open3.capture3('git', '--git-dir', @git_dir, *args, binmode: true)
      raise Refused, "git #{args.first} failed in #{@git_dir}: #{err.dup.force_encoding(Encoding::UTF_8).scrub.strip}" unless status.success?

      out
    end
  end
end

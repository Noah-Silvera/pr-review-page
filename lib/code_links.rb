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
    SPAN_PATH = /\A#{FILE}(?:#{COLON_LINES}|#{LINES_WORD.call('m1', 'm2')})?\z/
    SCAN = %r{
      (?<skip>!?\[[^\]\n]*\]\([^)\n]*\)|https?://\S+)
      |(?<span>`[^`\n]+`)(?<tail>#{LINES_WORD.call('t1', 't2')})?
      |(?<![\w/.@-])#{FILE}(?:#{COLON_LINES}|#{LINES_WORD.call('m1', 'm2')})?
      |(?<![\w])(?<const>[A-Z]\w*(?:::[A-Z]\w*)+)(?!\w)
    }x
    FENCE_OPEN = /\A {0,3}(`{3,}(?=[^`]*\z)|~{3,})/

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
      @check = check
      @gems = gems
      @checked = {}
    end

    def rewrite(text, at: nil)
      @at = at ? @commits[at] ||= commit(at, 'commit') : @head
      links = []
      unlinked = []
      fence = nil
      lines = text.to_s.lines.map do |line|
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
        next match[0] unless ref

        original = ref.tail ? match[0] : match[0].delete_suffix(match[:tail].to_s)
        url, reason = resolve(ref)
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
        path_reference(match[:pfile], match[:ext], match[:l1] || match[:m1], match[:l2] || match[:m2])
      else
        Ref.new(:constant, match[:const])
      end
    end

    def span_reference(match)
      content = match[:span][1..-2].strip
      if content.match?(CONSTANT_SPAN)
        Ref.new(:constant, content.delete_prefix('::'))
      elsif (inner = content.match(SPAN_PATH))
        first = inner[:l1] || inner[:m1]
        last = inner[:l2] || inner[:m2]
        tail = first.nil? && !match[:tail].nil?
        first, last = match[:t1], match[:t2] if tail
        path_reference(inner[:pfile], inner[:ext], first, last, tail)
      end
    end

    def path_reference(file, ext, first, last, tail = false)
      return unless extensions.include?(ext)

      Ref.new(:path, file, first&.to_i, last&.to_i, tail)
    end

    def resolve(ref)
      @resolved[[@at, *ref.to_a.first(4)]] ||= begin
        target, reason = ref.kind == :path ? resolve_path(ref) : resolve_constant(ref)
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

    def resolve_path(ref)
      path, reason = find_path(ref.name)
      return [nil, reason] unless path

      first = ref.first
      return [[path, ''], nil] unless first
      return [nil, 'lines differ between the finding commit and head'] unless at_tree[path] == tree(@head)[path]

      last = ref.last || first
      return [nil, 'lines outside the file'] unless first >= 1 && last >= first && last <= line_count(path)

      [[path, first == last ? "#L#{first}" : "#L#{first}-L#{last}"], nil]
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

    def line_count(path) = contents(path).lines.size

    def contents(path) = @blobs[at_tree.fetch(path)] ||= git('cat-file', '-p', at_tree.fetch(path)).force_encoding(Encoding::UTF_8).scrub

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

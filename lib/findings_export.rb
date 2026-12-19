require 'json'
require 'fileutils'
require 'optparse'
require_relative 'commands'
require_relative 'schema'
require_relative 'anchor'
require_relative 'fix_plan'
require_relative 'reproduction'

module GenerateReviewArtifact
  module FindingsExport
    Refused = Commands::Refused

    USAGE = 'findings export <owner/repo/n> --out <file>'.freeze
    FIELDS = %w[id label tag deferred_to confidence subject explanation impact root_cause root_cause_basis behavior_claim reproduction_steps
                suggestion suggestion_code ask_starters file line commit line_text found_by merged_from fingerprint].freeze
    DROPPED_FIELDS = %w[label tag subject explanation file line reason].freeze
    DROPPED_ID = /\Adropped-(\d+)\z/
    EXTENSIONS = { 'jpeg' => '.jpg', 'webp' => '.webp', 'png' => '.png' }.freeze
    NEAR = 5
    SAME_TEXT = 10

    module_function

    def run(arguments, site:, github_for:)
      out = nil
      rest = OptionParser.new { |o| o.on('--out FILE') { out = it } }.parse(arguments)
      raise Refused, USAGE unless rest.size == 1 && out

      key = rest.first
      meta = site.doc(key, 'review', 'meta') || raise(Refused, "no page for #{key}")
      docs = site.docs(key)
      pr = meta.dig('data', 'pr').slice('repo', 'number')
      head = Head.new(github_for.call(pr['repo']), pr['number'])
      shots = {}
      findings, dropped = docs.select { it['collection'] == 'findings' && it.dig('data', 'source') == 'claude' }.partition { !it['id'].match?(DROPPED_ID) }
      file = {
        'pr' => pr,
        'commits' => Array(meta.dig('data', 'commits')).reject { it['verdict'].nil? }.map { it.slice('sha', 'verdict') },
        'findings' => findings.sort_by { FixPlan.order(it['id']) }.map { finding(it, docs, head, shots, out) },
        'dropped' => dropped.sort_by { it['id'][DROPPED_ID, 1].to_i }.map { candidate(it['data'], head) }
      }
      problems = Schema.problems(file)
      raise Refused, "the page's findings do not make a findings file build accepts; nothing was written:\n#{problems.join("\n")}" if problems.any?

      write(out, file, shots)
      puts "exported #{file['findings'].size} findings, #{file['dropped'].size} ruled out, #{file['commits'].size} commit verdicts " \
           "to #{out} (lines at the PR head #{head.sha[0, 10]})"
    rescue OptionParser::ParseError => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def finding(doc, docs, head, shots, out)
      data = doc['data']
      entry = data.slice(*FIELDS).merge('id' => doc['id'], 'line' => head_line(doc['id'], data, head)).compact
      list = reproductions(doc['id'], docs, shots, out)
      list.empty? ? entry : entry.merge('reproductions' => list)
    end

    def candidate(data, head)
      text = data['file'] && head.text(data['file'], head.sha)
      line = data['line_text'] && Anchor.relocate(text, data['line'], data['line_text'])
      data.slice(*DROPPED_FIELDS).merge(line ? { 'line' => line } : {}).compact
    end

    def head_line(id, data, head)
      line = data['line']
      commit = data['commit']
      return line unless data['line_basis'] == 'commit' && head.commit?(commit) && commit != head.sha

      text = head.text(data['file'], commit)
      return line if text.nil?

      head_text = head.text(data['file'], head.sha)
      patch = head.patch(commit, data['file'])
      forward = ->(candidate) { Anchor.commit_line(head_text, text, candidate, patch) }
      tried = candidates(head_text, text, line, data['line_text'] || Anchor.line_at(text, line))
      found = tried.find { forward.call(it) == line }
      return found if found

      nearest = tried.min_by { ((forward.call(it) || Float::INFINITY) - line).abs }
      warn "review-page: #{id}: no line of #{data['file']} at the PR head #{head.sha[0, 10]} maps back to line #{line} of #{commit[0, 10]}; " \
           "exported line #{nearest}, which a rebuild puts on line #{forward.call(nearest)}, and publish --replace re-anchors the doc there"
      nearest
    end

    def candidates(head_text, text, line, wanted)
      rows = head_text.to_s.lines(chomp: true)
      guess = Anchor.map_line(text, head_text, line) || line
      same = rows.each_index.select { rows[it] == wanted }.map { it + 1 }.min_by(SAME_TEXT) { (it - guess).abs }
      near = (-NEAR..NEAR).map { guess + it }.select { it.between?(1, rows.size) }
      [*same, (guess if guess.between?(1, rows.size)), line, *near].compact.uniq
    end

    def reproductions(id, docs, shots, out)
      walks = docs.select { it['collection'] == 'walk' }.to_h { [it['id'], it['data']] }
      docs.select { it['collection'] == 'reproduction' && it.dig('data', 'finding') == id }.map do |doc|
        entry = doc['data'].except('finding', 'at')
        next entry unless entry['runs'].is_a?(Array)

        entry.merge('runs' => entry['runs'].map { |run| run.is_a?(Hash) && run['screenshots'].is_a?(Array) ? run.merge('screenshots' => run['screenshots'].map { screenshot(it, walks, shots, out) }) : run })
      end
    end

    def screenshot(name, walks, shots, out)
      found = walks[name]&.dig('data_url').to_s.match(%r{\Adata:image/(\w+);base64,(.*)\z}m)
      raise Refused, "the screenshot #{name} is not on the page; nothing was written" unless found && EXTENSIONS.key?(found[1])

      path = File.join("#{File.basename(out, '.*')}-screenshots", "#{name}#{EXTENSIONS[found[1]]}")
      shots[path] = found[2].unpack1('m')
      path
    end

    def write(out, file, shots)
      dir = File.dirname(File.expand_path(out))
      shots.each do |path, bytes|
        FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
        File.binwrite(File.join(dir, path), bytes)
      end
      FileUtils.mkdir_p(dir)
      File.write(out, "#{JSON.pretty_generate(file)}\n")
    end

    class Head
      def initialize(github, number)
        @github = github
        @number = number
        @texts = {}
        @patches = {}
      end

      def sha = @sha ||= @github.rest("pulls/#{@number}")['head']['sha']

      def commit?(sha) = (@shas ||= @github.rest_all("pulls/#{@number}/commits").map { it['sha'] }).include?(sha)

      def text(path, ref) = @texts.fetch([path, ref]) { @texts[[path, ref]] = @github.text_at(path, ref) }

      def patch(sha, path)
        @patches[sha] ||= Array(@github.rest("commits/#{sha}")['files'])
        @patches[sha].find { it['filename'] == path }&.dig('patch')
      end
    end
  end
end

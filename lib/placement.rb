require 'set'
require_relative 'anchor'
require_relative 'rewritten'

module GenerateReviewArtifact
  module Placement
    Item = Data.define(:collection, :id, :sha, :path, :line, :text)

    NAME = /\A[A-Za-z0-9_-]{1,100}\z/

    module_function

    def compute(data, docs)
      return [{}, []] unless data['commits']

      current = Array(data['commits']).map { it['sha'] }
      pairs = Rewritten.pairs(data['rewritten_commits'], data['commits'])
      placed = {}
      lines = []
      items(data, docs, current).each do |item|
        paired = pairs[item.sha]
        doc = place_doc(item, paired, locate(data, item, paired))
        placed["place/#{item.collection}_#{item.id}"] = doc
        lines << describe(item, doc)
      end
      [placed, lines]
    end

    def items(data, docs, current)
      docs.filter_map do |doc|
        item = case doc['collection']
               when 'findings' then finding_item(data, doc)
               when 'threads' then thread_item(data, doc)
               end
        item if item && !current.include?(item.sha) && item.sha && "#{item.collection}_#{item.id}".match?(NAME)
      end
    end

    def finding_item(data, doc)
      finding = doc['data']
      return if finding['decision'] == 'dropped' || finding['file'].nil? || finding['line'].nil? || finding['side'] == 'LEFT'

      text = finding['line_text'] || Anchor.line_at(Rewritten.known_text(data, finding['commit'], finding['file']), finding['line'])
      Item.new('findings', doc['id'], finding['commit'], finding['file'], finding['line'], text)
    end

    def thread_item(data, doc)
      thread = doc['data']
      anchor = thread['anchor']
      return if thread['status'] == 'resolved' || anchor.nil? || anchor['path'].nil? || anchor['start'].nil? || anchor['side'] == 'LEFT'

      Item.new('threads', doc['id'], anchor['commit'], anchor['path'], anchor['start'], Anchor.line_at(Rewritten.known_text(data, anchor['commit'], anchor['path']), anchor['start']))
    end

    def locate(data, item, paired)
      line = paired && Anchor.relocate(text_in(data, paired, item.path), item.line, item.text)
      return [paired, line, 'paired'] if line

      sha, line = blame(data, item)
      sha && [sha, line, 'blame']
    end

    def text_in(data, sha, path) = Rewritten.known_text(data, sha, path)

    def blame(data, item)
      head = Array(data.dig('head', 'files')).find { it['path'] == item.path }
      head_text = head && data['blobs'][head['blob']]
      return if head_text.nil? || item.text.nil?

      rows = head_text.lines(chomp: true)
      hits = rows.each_index.select { rows[it] == item.text }
      return unless hits.one?

      sha = Anchor.commit_for(data['commits'], item.path, hits.first + 1)
      return unless sha

      commit_text = text_in(data, sha, item.path)
      kept = sha == data.dig('head', 'sha') || commit_text == head_text
      line = commit_text.nil? || kept ? hits.first + 1 : Anchor.head_to_commit(head_text, commit_text, hits.first + 1)
      line && [sha, line]
    end

    def place_doc(item, paired, found)
      base = { 'item' => "#{item.collection}/#{item.id}", 'from' => item.sha }
      return base.merge('commit' => found[0], 'line' => found[1], 'outdated' => false, 'how' => found[2]) if found

      base.merge('commit' => paired, 'line' => nil, 'outdated' => true, 'how' => paired ? 'paired' : 'none')
    end

    def describe(item, doc)
      label = item.collection == 'findings' ? item.id : "thread #{item.id}"
      from = item.sha[0, 10]
      return "#{label}: #{from} → #{doc['commit'][0, 10]} line #{doc['line']} (#{doc['how']})" unless doc['outdated']

      doc['commit'] ? "#{label}: #{from} outdated, #{doc['commit'][0, 10]} no longer holds it" : "#{label}: #{from} outdated, nothing pairs"
    end
  end
end

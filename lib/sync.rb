require 'json'
require 'time'
require 'digest'
require_relative 'anchor'
require_relative 'schema'
require_relative 'local_terms'
require_relative 'registry'
require_relative 'evidence'
require_relative 'push_recorder'

module GenerateReviewArtifact
  class Sync
    class Refused < StandardError; end

    PRIVATE = %w[add_to_review update_comment remove_from_review add_reply update_reply remove_reply].freeze
    REPRO_SPEC_SUMMARY = '<details><summary>Reproduction</summary>'.freeze
    LABEL_PREFIX = /\A\s*\**([a-z-]+)(?: \(([a-z-]+)(?: to ((?:[^()]|\([^()]*\))+))?\))?(?::\**|\**:)\s*/i

    READ_QUERY = <<~GRAPHQL.freeze
      query($owner:String!,$name:String!,$number:Int!){viewer{login}
        repository(owner:$owner,name:$name){pullRequest(number:$number){id state headRefOid
          reviews(first:100){nodes{id databaseId state body url submittedAt author{login __typename}
            comments(first:100){nodes{id databaseId path line originalLine body url subjectType createdAt
              replyTo{databaseId} author{login __typename} commit{oid} originalCommit{oid}}}}}
          reviewThreads(first:100){nodes{id isResolved diffSide comments(first:1){nodes{databaseId}}}}
          comments(first:100){nodes{id databaseId body url createdAt author{login __typename}}}}}}
    GRAPHQL

    def self.default_publisher(store)
      require_relative 'repro_publisher'
      ReproPublisher.new(store.meta.dig('pr', 'repo').to_s)
    end

    def initialize(store, github, clock: -> { Time.now.utc.iso8601 }, terms: LocalTerms.load, publisher: Registry.repro_publisher || Sync.default_publisher(store))
      @store = store
      @github = github
      @clock = clock
      @terms = terms
      @linked = {}
      @linked_replies = {}
      @removed_replies = []
      @texts = {}
      @problems = []
      @done = []
      @removed = []
      @publisher = publisher
      @published = {}
      @repro_bodies = {}
    end

    def run(apply: nil, confirm: nil, allow_unproven: [])
      state = observe
      @push_docs = record_pushes(state)
      actions = plan(state)
      leaks = leaks(actions, state)
      raise Refused, "not applying anything:\n#{leaks.join("\n")}\nedit those on the page, then sync again" if apply && leaks.any?

      @problems.concat(leaks)
      if apply == 'private'
        actions.select { PRIVATE.include?(it['kind']) }.each { execute(it, state) }
        state = observe
        actions = plan(state)
      elsif apply == 'public'
        refuse_public!(actions, confirm, allow_unproven)
        actions.reject { PRIVATE.include?(it['kind']) }.each { execute(it, state) }
        state = observe
        actions = plan(state)
      end
      @problems.concat(unproven(unsent))
      @problems.concat(@findings.filter_map do |fid, finding|
        problem = Evidence.rule_on?(pr) && @gh.dig(fid, 'state') != 'posted' && Evidence.steps_problem(finding, @repro[fid], pr['review_app'])
        "#{fid}: #{problem['reason']}" if problem
      end)
      {
        'plan' => { 'actions' => actions, 'public_hash' => public_hash(actions), 'problems' => @problems },
        'docs' => docs(state),
        'report' => report(state, actions),
        'refused' => false
      }
    end

    private

    def pr = @store.meta['pr']

    def observe
      @texts = {}
      data = @github.graphql(READ_QUERY, owner: @github.owner, name: @github.name, number: pr['number'])
      pull = data['repository']['pullRequest']
      viewer = data['viewer']['login']
      sides = pull['reviewThreads']['nodes'].to_h { [it.dig('comments', 'nodes', 0, 'databaseId'), it['diffSide']] }
      comments = pull['reviews']['nodes'].flat_map do |review|
        review['comments']['nodes'].map do |c|
          {
            'node_id' => c['id'], 'id' => c['databaseId'], 'path' => c['path'], 'line' => c['line'] || c['originalLine'], 'side' => sides[c['databaseId']],
            'outdated' => c['line'].nil?, 'body' => c['body'], 'url' => c['url'], 'subject_type' => c['subjectType'],
            'reply_to' => c.dig('replyTo', 'databaseId'), 'author' => c.dig('author', 'login'), 'author_bot' => c.dig('author', '__typename') == 'Bot',
            'commit' => c.dig('commit', 'oid') || c.dig('originalCommit', 'oid'), 'created_at' => c['createdAt'],
            'state' => review['state'] == 'PENDING' ? 'pending' : 'posted', 'review_id' => review['id']
          }
        end
      end
      pending = pull['reviews']['nodes'].find { it['state'] == 'PENDING' && it.dig('author', 'login') == viewer }
      issue_comments = pull.dig('comments', 'nodes').to_a.map do |c|
        { 'id' => c['databaseId'], 'node_id' => c['id'], 'body' => c['body'], 'url' => c['url'], 'created_at' => c['createdAt'], 'state' => 'posted',
          'author' => c.dig('author', 'login'), 'bot' => c.dig('author', '__typename') == 'Bot' }
      end
      review_bodies = pull['reviews']['nodes'].select { it['state'] != 'PENDING' && Schema.written?(it['body']) }.map do |r|
        { 'key' => "review-#{r['databaseId']}", 'author' => r.dig('author', 'login'), 'body' => r['body'], 'url' => r['url'], 'created_at' => r['submittedAt'],
          'bot' => r.dig('author', '__typename') == 'Bot' }
      end
      top_level = [*issue_comments.map { it.slice('author', 'body', 'url', 'created_at', 'bot').merge('key' => "issue-#{it['id']}") }, *review_bodies]
      pull_files = @github.rest_all("pulls/#{pr['number']}/files")
      files = pull_files.to_h { [it['filename'], Anchor.right_lines(it['patch'])] }
      removed = pull_files.to_h { [it['filename'], Anchor.removed_lines(it['patch'])] }
      {
        'review_ids' => pull['reviews']['nodes'].map { it['id'] },
        'pr_id' => pull['id'], 'pr_state' => pull['state'], 'head_sha' => pull['headRefOid'], 'viewer' => viewer,
        'comments' => comments, 'files' => files, 'removed' => removed, 'issue_comments' => issue_comments,
        'top_level' => top_level.reject { it['bot'] || it['author'].to_s.end_with?('[bot]') }.map { it.slice('key', 'author', 'body', 'url', 'created_at') },
        'thread_by_root' => pull['reviewThreads']['nodes'].to_h { [it.dig('comments', 'nodes', 0, 'databaseId'), it['id']] },
        'resolved_threads' => pull['reviewThreads']['nodes'].select { it['isResolved'] }.map { it['id'] },
        'pending_review' => pending && { 'id' => pending['id'], 'comment_count' => pending['comments']['nodes'].size },
        'reviews' => pull['reviews']['nodes'].reject { it['state'] == 'PENDING' }.map do
          { 'author' => it.dig('author', 'login'), 'state' => it['state'], 'submitted_at' => it['submittedAt'], 'url' => it['url'] }
        end
      }.tap do
        @top_level = it['top_level']
        reconcile(it)
      end
    end

    def record_pushes(state)
      docs, problems = PushRecorder.new(@store, @github, at: @clock.call).run(state['head_sha'])
      @problems.concat(problems)
      docs
    end

    def reconcile(state)
      @findings = @store.findings.transform_values(&:dup)
      @repro_bodies.each { |fid, body| @findings[fid]['body'] = body if @findings[fid] }
      @repro = @store.repro.merge(@published)
      @gh = @store.gh.transform_values(&:dup)
      @thread_by_root = state['thread_by_root']
      @resolved_threads = state['resolved_threads']
      by_id =state['comments'].to_h { [it['id'], it] }
      @gh.each do |fid, link|
        next if link['state'] == 'none'

        comment = by_id[link['comment_id']]
        if comment.nil? && (@removed.include?(fid) || @findings.dig(fid, 'parked'))
          @gh[fid] = { 'state' => 'none' }
        elsif comment.nil?
          comment_gone(fid, link, state)
        else
          refresh_link(fid, comment)
        end
      end
      @linked.each { |fid, comment_id| refresh_link(fid, by_id[comment_id]) if by_id[comment_id] }
      reconcile_replies(by_id, state)
      linked_ids = @gh.values.map { it['comment_id'] }.compact
      state['comments'].each do |comment|
        next if linked_ids.include?(comment['id']) || comment['reply_to']

        fid = match_finding(comment, state)
        if fid
          @problems << "#{fid}: matches your comment on GitHub, so it is no longer parked" if @findings[fid].delete('parked')
          @findings[fid].delete('parked_at')
          @findings[fid]['decision'] = 'approved' if %w[open dropped].include?(@findings[fid]['decision'])
          @findings[fid].merge!('finalized' => true, 'finalized_at' => @clock.call) unless @findings[fid]['finalized']
          @findings[fid]['body'] = comment['body']
          @gh[fid] = { 'body_synced' => comment['body'] }
          refresh_link(fid, comment)
        else
          import(comment, state)
        end
        linked_ids << comment['id']
      end
      reply_ids = @gh_reply.values.map { it['comment_id'] }.compact + @linked_replies.values
      state['comments'].select { it['reply_to'] && !reply_ids.include?(it['id']) }.each do |reply|
        fid, = @gh.find { |_, link| link['comment_id'] == reply['reply_to'] }
        (@gh[fid]['replies'] ||= []) << reply.slice('author', 'author_bot', 'body', 'url', 'created_at') if fid
      end
    end

    def comment_gone(fid, link, state)
      return discarded(fid) unless kept_review?(link, state)
      return if node_exists?(link['node_id'])

      finding = @findings[fid]
      if finding && %w[approved post_now].include?(finding['decision'])
        finding.merge!('decision' => 'dropped', 'deleted_on_github_at' => @clock.call)
        unlock(finding)
        @problems << "#{fid}: you deleted its pending comment on GitHub; dropped"
      end
      @gh[fid] = { 'state' => 'none' }
    end

    def discarded(fid)
      @problems << "#{fid}: its GitHub comment is gone (deleted or the pending review was discarded); set back to open"
      @gh[fid] = { 'state' => 'none' }
      return unless @findings[fid]

      @findings[fid]['decision'] = 'open'
      unlock(@findings[fid])
    end

    def unlock(finding)
      finding.merge!('finalized' => false, 'finalized_at' => nil) if finding['finalized']
    end

    def unlock_reply(assess)
      assess.merge!('reply_finalized' => false, 'reply_finalized_at' => nil) if assess['reply_finalized']
    end

    def kept_review?(link, state) = link['state'] == 'pending' && link['review_id'] && state['review_ids'].include?(link['review_id'])

    def node_exists?(node_id)
      !@github.graphql('query($id:ID!){node(id:$id){id}}', id: node_id)['node'].nil?
    rescue GitHubError => e
      raise unless e.message.include?('Could not resolve to a node')

      false
    end

    def reconcile_replies(by_id, state)
      @assess = @store.assess.transform_values(&:dup)
      @gh_reply = @store.gh_reply.transform_values(&:dup)
      issues = state['issue_comments'].to_h { [it['id'], it] }
      lookup = ->(aid) { @assess.dig(aid, 'comment') ? issues : by_id }
      @gh_reply.each do |aid, link|
        next if link['state'] == 'none'

        comment = lookup.(aid)[link['comment_id']]
        if comment.nil? && @removed_replies.include?(aid)
          @gh_reply[aid] = { 'state' => 'none' }
        elsif comment.nil?
          reply_gone(aid, link, state)
        else
          refresh_reply(aid, comment)
        end
      end
      @linked_replies.each { |aid, comment_id| refresh_reply(aid, lookup.(aid)[comment_id]) if lookup.(aid)[comment_id] }
    end

    def reply_gone(aid, link, state)
      unless kept_review?(link, state)
        @problems << "#{aid}: its reply is gone (deleted or the pending review was discarded); set back to open"
        @gh_reply[aid] = { 'state' => 'none' }
        if @assess[aid]
          @assess[aid]['reply_decision'] = 'open'
          unlock_reply(@assess[aid])
        end
        return
      end
      return if node_exists?(link['node_id'])

      if @assess[aid] && @assess[aid]['reply_decision'] == 'approved'
        @assess[aid].merge!('reply_decision' => 'dropped', 'deleted_on_github_at' => @clock.call)
        unlock_reply(@assess[aid])
        @problems << "#{aid}: its reply is gone from your pending review; dropped"
      end
      @gh_reply[aid] = { 'state' => 'none' }
    end

    def refresh_reply(aid, comment)
      link = @gh_reply[aid] ||= {}
      link.merge!('state' => comment['state'], 'comment_id' => comment['id'], 'node_id' => comment['node_id'],
                  'review_id' => comment['review_id'], 'url' => comment['url'], 'body_synced' => comment['body'], 'created_at' => comment['created_at'])
    end

    def refresh_link(fid, comment)
      link = @gh[fid] ||= {}
      finding = @findings[fid]
      synced = link['body_synced']
      conflict = false
      if comment['state'] == 'pending' && finding && synced && comment['body'] != synced
        if finding['body'] == synced
          finding['body'] = comment['body']
        elsif finding['body'] != comment['body']
          conflict = true
          @problems << "#{fid}: edited both here and on GitHub; copy one version over the other, then sync"
        end
      end
      thread_id = @thread_by_root&.dig(comment['id'])
      resolved = @resolved_threads.to_a.include?(thread_id)
      resolved_at = resolved ? (link['resolved'] && link['resolved_at']) || @clock.call : nil
      link.merge!(
        'state' => comment['state'], 'comment_id' => comment['id'], 'node_id' => comment['node_id'],
        'review_id' => comment['review_id'], 'path' => comment['path'], 'line' => comment['line'], 'url' => comment['url'],
        'author' => comment['author'], 'author_bot' => comment['author_bot'], 'outdated' => comment['outdated'], 'replies' => [],
        'created_at' => comment['created_at'], 'thread_id' => thread_id, 'resolved' => resolved, 'resolved_at' => resolved_at
      )
      link['body_synced'] = comment['body'] unless conflict
    end

    def match_finding(comment, state)
      return nil unless comment['author'] == state['viewer']

      candidates = @findings.select do |fid, f|
        f['source'] != 'github' && f['file'] == comment['path'] && (@gh[fid].nil? || @gh[fid]['state'] == 'none') &&
          (f['body'] == comment['body'] || (!f['parked'] && !f['finalized'] && same_line?(f, comment)))
      end
      candidates.find { |_, f| f['body'] == comment['body'] }&.first || (candidates.one? ? candidates.keys.first : nil)
    end

    def same_line?(finding, comment)
      return false unless (finding['side'] || 'RIGHT') == (comment['side'] || 'RIGHT')
      return finding['commit'] == comment['commit'] && finding['line'] == comment['line'] if finding['side'] == 'LEFT'
      return finding['line'] == comment['line'] if finding['commit'] == comment['commit']

      head = if finding['line_basis'] == 'commit'
               Anchor.follow(text(finding['file'], finding['commit']), text(finding['file'], comment['commit']), finding['line'], finding['line_text'])
             else
               Anchor.relocate(text(finding['file'], comment['commit']), finding['line'], finding['line_text'])
             end
      head == comment['line']
    end

    def import(comment, state)
      fid = "gh-#{comment['id']}"
      prefix = comment['body'].match(LABEL_PREFIX)
      label = prefix && prefix[1].downcase
      line_text = Anchor.line_at(text(comment['path'], comment['commit']), comment['line'])
      @findings[fid] = {
        'id' => fid, 'source' => 'github', 'author' => comment['author'],
        'label' => Schema::LABELS.include?(label) ? label : (label == 'nit' ? 'nitpick' : 'comment'),
        'tag' => prefix && prefix[2]&.downcase, 'confidence' => nil,
        'subject' => comment['body'].sub(LABEL_PREFIX, '').lines.first.to_s.delete('*').strip[0, 140],
        'explanation' => '', 'file' => comment['path'], 'line' => comment['line'], 'commit' => comment['commit'],
        'line_text' => line_text, 'decision' => comment['author'] == state['viewer'] && comment['state'] == 'pending' ? 'approved' : 'open',
        'body' => comment['body'], 'claude_body' => nil, 'reason' => nil
      }
      @findings[fid]['deferred_to'] = prefix[3] if prefix && prefix[3]
      @gh[fid] = { 'body_synced' => comment['body'] }
      refresh_link(fid, comment)
    end

    def plan(state)
      actions = []
      held = plan_repro(actions)
      @findings.each do |fid, f|
        next if f['source'] == 'github' && @gh.dig(fid, 'author') != state['viewer']
        next if held.include?(fid)

        link = @gh[fid] || {}
        decision = effective_decision(f)
        problem = @problems.any? { it.start_with?("#{fid}:") }
        case link['state'] || 'none'
        when 'none'
          if %w[approved post_now].include?(decision)
            anchor = anchor_for(fid, f, state)
            actions << anchor.merge('kind' => decision == 'approved' ? 'add_to_review' : 'post_single', 'finding' => fid) if anchor
          end
        when 'pending'
          if %w[open dropped].include?(decision)
            actions << { 'kind' => 'remove_from_review', 'finding' => fid, 'node_id' => link['node_id'] } unless f['parked'] && problem
          elsif f['body'] != link['body_synced'] && !problem
            actions << { 'kind' => 'update_comment', 'finding' => fid, 'node_id' => link['node_id'], 'body' => f['body'] }
          end
          @problems << "#{fid}: already in your pending review; submit the review, or take it out before posting it alone" if decision == 'post_now'
        end
      end
      plan_replies(state, actions)
      submit = @store.submit
      handled = @submit_handled || @store.snapshot&.dig('last_submit_handled')
      if submit && submit['want'] == 'submitted' && submit['requested_at'] != handled
        if held.any?
          @problems << "the review is not submitted while #{@unwritten.join(', ')} #{@unwritten.size == 1 ? 'has' : 'have'} no written comment: write it on the page or take it out, then sync again" if @unwritten.any?
          @problems << "the review is not submitted while a repro is unpublished: publish it, let its comment update, then sync again" if (held - @unwritten).any?
        elsif submitted_since?(state, submit['requested_at'])
          @submit_handled = submit['requested_at']
        elsif (submit['event'] || 'COMMENT') == 'COMMENT' && !Schema.written?(submit['body']) && state.dig('pending_review', 'comment_count').to_i.zero? &&
              actions.none? { PRIVATE.include?(it['kind']) }
          @submit_handled = submit['requested_at'] if actions.empty?
        else
          actions << { 'kind' => 'submit_review', 'event' => submit['event'] || 'COMMENT', 'body' => submit['body'].to_s,
                       'requested_at' => submit['requested_at'], 'review_id' => state.dig('pending_review', 'id') }
        end
      end
      actions
    end

    def plan_repro(actions)
      @unwritten = []
      @findings.each_with_object([]) do |(fid, f), held|
        if unwritten?(fid, f)
          @problems << "#{fid}: the comment is empty; write it on the page"
          @unwritten << fid
          held << fid
          next
        end

        record = @repro[fid]
        add_default_repro_block(fid, f, record)
        refresh_repro_block(fid, f, record)
        next unless record.is_a?(Hash) && record['subject'] && %w[approved post_now].include?(effective_decision(f)) && repro_pending?(fid, f['body'])

        require_relative 'repro_store'
        if (entry = ReproStore.published_for(record).last)
          @repro_bodies[fid] = f['body'] = f['body'].sub(repro_block(fid)) { repro_links(fid, published_links(record, entry)) }
          next
        end

        held << fid
        raise ReproPublisherError, 'repro publishing is not configured' unless @publisher

        preview = @publisher.preview(pr['number'], fid)
        actions << { 'kind' => 'publish_repro', 'finding' => fid, 'branch' => preview['branch'], 'sha' => preview['sha'],
                     'parent' => preview['parent'], 'files' => preview['files'].map { it['path'] }, 'message' => preview['message'],
                     'removal' => preview['removal'], 'block' => repro_links(fid, preview) }
      rescue ReproPublisherError => e
        @problems << "#{fid}: its repro cannot be published, so its comment is held: #{e.message}"
      end
    end

    def published_links(record, entry)
      base = "https://github.com/#{pr['repo']}"
      { 'verdict' => record['verdict'], 'title' => entry['title'] || 'this repro', 'runs' => record['runs'],
        'commit_url' => "#{base}/commit/#{entry['sha']}",
        'removal' => entry['removal']&.merge('commit_url' => "#{base}/commit/#{entry.dig('removal', 'sha')}"),
        'files' => Array(entry['files']).map { { 'path' => it, 'url' => "#{base}/blob/#{entry['sha']}/#{it}" } } }
    end

    def refresh_repro_block(fid, finding, record)
      block = finding['body'].to_s[repro_block(fid)]
      return unless block && record.is_a?(Hash) && record['subject'] && !block.include?(REPRO_SPEC_SUMMARY) && generated_block?(block)
      return unless %w[none pending].include?(@gh.dig(fid, 'state') || 'none')

      require_relative 'repro_store'
      entry = ReproStore.published_for(record).last or return
      fresh = repro_links(fid, published_links(record, entry))
      @repro_bodies[fid] = finding['body'] = finding['body'].sub(repro_block(fid)) { fresh } unless fresh == block
    end

    def generated_block?(block)
      inner = block.lines.map(&:chomp)[1..-2]
      inner.first.to_s.match?(/\A(Reproduced by|Checked by|Tried without the code by) /) &&
        inner.drop(1).all? { it.empty? || it.match?(%r{\A(- |What was removed: )\[[^\n]*\]\(https://\S+\)\z}) }
    end

    def add_default_repro_block(fid, finding, record)
      return unless @publisher && default_repro?(fid, finding, record)

      spec = record['spec_text'].to_s.sub(/\n+\z/, '')
      fence = File.extname(Array(record['spec_paths']).first.to_s).delete_prefix('.')
      finding['body'] = "#{finding['body'].to_s.rstrip}\n\n<!-- repro:start #{fid} -->\n#{REPRO_SPEC_SUMMARY}\n\n```#{fence}\n#{spec}\n```\n\n</details>\n<!-- repro:end #{fid} -->"
    end

    def default_repro?(fid, finding, record)
      record.is_a?(Hash) && record['subject'] && record['verdict'] == 'reproduced' &&
        (record['mode_kind'] != 'removal' || record['sensitivity'] == 'shown') &&
        %w[approved post_now].include?(effective_decision(finding)) && finding['repro_include'] != false &&
        !finding['body'].to_s.include?("<!-- repro:start #{fid} -->") && @gh.dig(fid, 'state') != 'posted'
    end

    def unwritten?(fid, finding)
      %w[approved post_now].include?(effective_decision(finding)) && %w[none pending].include?(@gh.dig(fid, 'state') || 'none') && !Schema.written?(finding['body'])
    end

    def effective_decision(finding) = finding['parked'] ? 'open' : finding['decision']

    def repro_block(fid) = /<!-- repro:start #{Regexp.escape(fid)} -->\n.*?\n<!-- repro:end #{Regexp.escape(fid)} -->/m

    def repro_pending?(fid, body)
      block = body.to_s[repro_block(fid)]
      block&.include?(REPRO_SPEC_SUMMARY) || false
    end

    def run_name(label, removal:) = @publisher ? @publisher.run_name(label, removal:) : label

    def repro_links(fid, preview)
      removal = preview['removal']
      verb = if removal then 'Tried without the code by'
             else preview['verdict'] == 'reproduced' ? 'Reproduced by' : 'Checked by'
             end
      runs = preview['files'].select { it['path'].start_with?('repro-runs/') }.map do |file|
        label = File.basename(file['path'], '.md')
        run = preview.dig('runs', label) || {}
        "- [#{run_name(label, removal: !removal.nil?)} `#{run['commit'].to_s[0, 10]}`: #{run['status']}](#{file['url']})"
      end
      removed = removal ? ['', "What was removed: [#{removal['title']}](#{removal['commit_url']})"] : []
      ["<!-- repro:start #{fid} -->", "#{verb} #{preview['title']}", *removed, '', *runs, "<!-- repro:end #{fid} -->"].join("\n")
    end

    def plan_replies(state, actions)
      @assess.each do |aid, a|
        link = @gh_reply[aid] || {}
        body = a['reply_body']
        approved = a['reply_decision'] == 'approved'
        case link['state'] || 'none'
        when 'none'
          next unless approved
          next @problems << "#{aid}: the reply is empty; write it on the page" unless Schema.written?(body)
          next actions << { 'kind' => 'post_comment', 'assess' => aid, 'body' => body } if a['comment']

          thread_id = reply_thread(aid, a, state)
          actions << { 'kind' => 'add_reply', 'assess' => aid, 'thread_id' => thread_id, 'body' => body } if thread_id
        when 'pending'
          if !approved
            actions << { 'kind' => 'remove_reply', 'assess' => aid, 'node_id' => link['node_id'] }
          elsif body != link['body_synced']
            next @problems << "#{aid}: the reply is empty; write it on the page" unless Schema.written?(body)

            actions << { 'kind' => 'update_reply', 'assess' => aid, 'node_id' => link['node_id'], 'body' => body }
          end
        end
      end
    end

    def reply_thread(aid, assess, state)
      return assess['thread'] if assess['thread'].to_s.start_with?('PRRT_')

      root = @gh.dig(assess['thread'], 'comment_id')
      if root.nil?
        @problems << "#{aid}: its finding is not on GitHub yet, so there is no thread to reply in; add the finding to your review, then sync"
        return nil
      end
      state['thread_by_root'][root] || begin
        @problems << "#{aid}: GitHub has no review thread for comment #{root}; sync again once it shows up"
        nil
      end
    end

    def submitted_since?(state, requested_at)
      state['reviews'].any? do
        it['author'] == state['viewer'] && it['submitted_at'] && Time.iso8601(it['submitted_at']) >= Time.iso8601(requested_at)
      end
    end

    def anchor_for(fid, finding, state)
      if finding['tag'] == 'pre-existing' && !finding['body'].to_s.include?('(pre-existing)')
        @problems << "#{fid}: is tagged pre-existing but its comment does not say so; start it with `**#{finding['label']} (pre-existing):**`"
        return nil
      end
      if finding['file'].nil? || finding['line'].nil?
        @problems << "#{fid}: has no file and line, so it cannot go inline; write it into the review summary instead"
        return nil
      end
      unless state['files'].key?(finding['file'])
        @problems << "#{fid}: #{finding['file']} is not part of this pull request, so GitHub cannot take a comment on it; write it into the review summary instead"
        return nil
      end
      return left_anchor(fid, finding, state) if finding['side'] == 'LEFT'

      head = state['head_sha']
      head_text = text(finding['file'], head)
      line = if finding['line_basis'] == 'commit'
               Anchor.follow(text(finding['file'], finding['commit']), head_text, finding['line'], finding['line_text'])
             else
               Anchor.relocate(head_text, finding['line'], finding['line_text'])
             end
      if line.nil?
        @problems << unplaceable(fid, finding, head_text)
        return nil
      end
      in_diff = state['files'].fetch(finding['file'], Set.new).include?(line)
      label = finding['tag'] == 'pre-existing' && finding['body'][LABEL_PREFIX]
      body = if in_diff then finding['body']
             elsif label then "#{label}Line #{line}:\n\n#{finding['body'].delete_prefix(label)}"
             else "Line #{line}:\n\n#{finding['body']}"
             end
      { 'path' => finding['file'], 'line' => line, 'subject_type' => in_diff ? 'LINE' : 'FILE', 'body' => body, 'commit' => head }
    end

    def left_anchor(fid, finding, state)
      removed = state['removed'].fetch(finding['file'], {})
      wanted = finding['line_text']
      hits = removed.select { |_, row| row == wanted }.keys
      line = removed[finding['line']] == wanted ? finding['line'] : (hits.one? ? hits.first : nil)
      if wanted.nil? || line.nil?
        @problems << "#{fid}: #{finding['file']}:#{finding['line']} is a removed line, and the pull request as a whole " \
                     "#{hits.size > 1 ? 'removes several identical lines, so it cannot tell which one this is' : 'does not remove it (a later commit may restore or change it)'}; " \
                     'comment on a nearby line that is in the diff instead'
        return nil
      end
      { 'path' => finding['file'], 'line' => line, 'side' => 'LEFT', 'subject_type' => 'LINE', 'body' => finding['body'], 'commit' => state['head_sha'] }
    end

    def unplaceable(fid, finding, head_text)
      here = "#{fid}: #{finding['file']}:#{finding['line']}"
      edit = "review-page findings edit #{pr['repo']}/#{pr['number']} #{fid} --line <head line>"
      return "#{here} was saved by an older plugin and may point at the wrong line; rebuild the page (`review-page build` then `review-page publish --dir <dir> --replace`) to re-anchor it, or choose its head line with `#{edit}`" unless finding['line_basis']

      count = head_text.to_s.lines(chomp: true).count(finding['line_text'])
      seen = count.zero? ? 'appears nowhere in the PR head' : "appears #{count} times in the PR head"
      at = finding['line_basis'] == 'commit' ? " at #{finding['commit'].to_s[0, 10]}" : ''
      "#{here}#{at} (`#{finding['line_text']}`) #{seen}, so it can't be placed; choose its head line with `#{edit}`"
    end

    def text(path, ref)
      @texts[[path, ref]] ||= @github.text_at(path, ref)
    end

    def leaks(actions, state)
      entries = actions.select { it['body'] }.map { [it['finding'] || it['assess'] || it['kind'], it['body']] }
      LocalTerms.problems(entries, @terms, -> { state['files'].keys.map { text(it, state['head_sha']) }.join("\n") })
    end

    def refuse_public!(actions, confirm, allowed)
      raise Refused, 'apply the private actions first (--apply private), then confirm the public ones' if actions.any? { PRIVATE.include?(it['kind']) }
      raise Refused, 'nothing public to apply' if public_hash(actions).nil?
      ids = unproven_ids(publishing(actions))
      if allowed.empty? && ids.any?
        raise Refused, "not posting:\n#{ids.map { "#{it}: #{Evidence.reason(@repro[it])}" }.join("\n")}\nadd reproduction steps on the page or with review-page findings edit, or untick Claims behaviour, then sync again; or add --allow-unproven #{ids.join(',')} when the reviewer's go names them"
      end
      unless allowed.sort == ids.sort
        difference = { 'missing' => ids - allowed, 'extra' => allowed - ids }.reject { _2.empty? }.map { "#{_1} #{_2.join(', ')}" }
        raise Refused, "--allow-unproven #{allowed.join(',')} is not the set of findings without a reproduction (#{ids.empty? ? 'none' : ids.join(', ')}): #{difference.join('; ')}"
      end
      raise Refused, "confirmation #{confirm} does not match the current public actions (#{public_hash(actions)}); show them again" unless confirm == public_hash(actions)
    end

    def unsent = @findings.keys.select { %w[approved post_now].include?(effective_decision(@findings[it])) && @gh.dig(it, 'state') != 'posted' }

    def publishing(actions)
      posted = actions.select { it['kind'] == 'post_single' }.map { it['finding'] }
      actions.any? { it['kind'] == 'submit_review' } ? (posted + unsent).uniq : posted
    end

    def unproven_ids(fids) = Evidence.rule_on?(pr) ? fids.select { Evidence.missing?(@findings[it], @repro[it], @store.reproductions[it]) } : []

    def unproven(fids) = unproven_ids(fids).map { "#{it}: #{Evidence.reason(@repro[it])}; sync --apply public refuses it unless --allow-unproven names it" }

    def public_hash(actions)
      public = actions.reject { PRIVATE.include?(it['kind']) }
      public.empty? ? nil : Digest::SHA256.hexdigest(JSON.generate(public))[0, 12]
    end

    def execute(action, state)
      case action['kind']
      when 'publish_repro'
        fid = action['finding']
        begin
          record = @publisher.publish(pr['number'], fid, action['sha'])
        rescue ReproPublisherError => e
          @problems << "#{fid}: publishing its repro failed, so its comment stays held: #{e.message}"
          return
        end
        @published[fid] = @publisher.site_record(record, repo_url: "https://github.com/#{pr['repo']}")
        @repro_bodies[fid] = @findings.dig(fid, 'body').to_s.sub(repro_block(fid)) { action['block'] }
      when 'add_to_review'
        review_id = state.dig('pending_review', 'id') || start_review(state)
        state['pending_review'] ||= { 'id' => review_id, 'comment_count' => 0 }
        input = { pullRequestReviewId: review_id, path: action['path'], body: action['body'], subjectType: action['subject_type'] }
        input.merge!(line: action['line'], side: action['side'] || 'RIGHT') if action['subject_type'] == 'LINE'
        result = @github.graphql('mutation($input:AddPullRequestReviewThreadInput!){addPullRequestReviewThread(input:$input){thread{comments(first:1){nodes{databaseId}}}}}', input:)
        @linked[action['finding']] = result.dig('addPullRequestReviewThread', 'thread', 'comments', 'nodes', 0, 'databaseId')
      when 'update_comment'
        @github.graphql('mutation($id:ID!,$body:String!){updatePullRequestReviewComment(input:{pullRequestReviewCommentId:$id,body:$body}){pullRequestReviewComment{id}}}', id: action['node_id'], body: action['body'])
      when 'remove_from_review'
        @github.graphql('mutation($id:ID!){deletePullRequestReviewComment(input:{id:$id}){pullRequestReview{id}}}', id: action['node_id'])
        @removed << action['finding']
      when 'add_reply'
        review_id = state.dig('pending_review', 'id') || start_review(state)
        state['pending_review'] ||= { 'id' => review_id, 'comment_count' => 0 }
        result = @github.graphql('mutation($review:ID!,$thread:ID!,$body:String!){addPullRequestReviewThreadReply(input:{pullRequestReviewId:$review,pullRequestReviewThreadId:$thread,body:$body}){comment{id databaseId url}}}', review: review_id, thread: action['thread_id'], body: action['body'])
        @linked_replies[action['assess']] = result.dig('addPullRequestReviewThreadReply', 'comment', 'databaseId')
      when 'update_reply'
        @github.graphql('mutation($id:ID!,$body:String!){updatePullRequestReviewComment(input:{pullRequestReviewCommentId:$id,body:$body}){pullRequestReviewComment{id}}}', id: action['node_id'], body: action['body'])
      when 'remove_reply'
        @github.graphql('mutation($id:ID!){deletePullRequestReviewComment(input:{id:$id}){pullRequestReview{id}}}', id: action['node_id'])
        @removed_replies << action['assess']
      when 'post_comment'
        @linked_replies[action['assess']] = @github.rest("issues/#{pr['number']}/comments", method: 'POST', body: { body: action['body'] })['id']
      when 'post_single'
        body = { body: action['body'], commit_id: action['commit'], path: action['path'] }
        body.merge!(action['subject_type'] == 'LINE' ? { line: action['line'], side: action['side'] || 'RIGHT' } : { subject_type: 'file' })
        @linked[action['finding']] = @github.rest("pulls/#{pr['number']}/comments", method: 'POST', body:)['id']
      when 'submit_review'
        if action['review_id']
          @github.graphql('mutation($id:ID!,$event:PullRequestReviewEvent!,$body:String){submitPullRequestReview(input:{pullRequestReviewId:$id,event:$event,body:$body}){pullRequestReview{url}}}', id: action['review_id'], event: action['event'], body: action['body'])
        else
          @github.graphql('mutation($pr:ID!,$event:PullRequestReviewEvent!,$body:String){addPullRequestReview(input:{pullRequestId:$pr,event:$event,body:$body}){pullRequestReview{url}}}', pr: state['pr_id'], event: action['event'], body: action['body'])
        end
        @submit_handled = action['requested_at']
      end
      @done << action
    end

    def start_review(state)
      result = @github.graphql('mutation($pr:ID!,$commit:GitObjectID!){addPullRequestReview(input:{pullRequestId:$pr,commitOID:$commit}){pullRequestReview{id}}}', pr: state['pr_id'], commit: state['head_sha'])
      result.dig('addPullRequestReview', 'pullRequestReview', 'id')
    end

    def docs(state)
      snapshot = {
        'synced_at' => @clock.call, 'head_sha' => state['head_sha'], 'pr_state' => state['pr_state'], 'viewer' => state['viewer'],
        'pending_review' => state['pending_review'], 'reviews' => state['reviews'], 'comments' => state['top_level'], 'problems' => @problems.uniq,
        'last_submit_handled' => @submit_handled || @store.snapshot&.dig('last_submit_handled')
      }
      out = { 'github/snapshot' => snapshot, **@push_docs }
      @gh.each { |fid, link| out["gh/#{fid}"] = link unless @store.gh[fid] == link }
      @findings.each { |fid, f| out["findings/#{fid}"] = f unless @store.findings[fid] == f }
      @gh_reply.each { |aid, link| out["gh_reply/#{aid}"] = link unless @store.gh_reply[aid] == link }
      @assess.each { |aid, a| out["assess/#{aid}"] = a unless @store.assess[aid] == a }
      @published.each do |fid, record|
        kept = @store.runner_docs[fid]
        out["reproduction/#{Reproduction.doc_id(fid, Reproduction::RUNNER)}"] = Reproduction.runner_doc(fid, record, repo: pr['repo'], kept:, at: kept&.dig('at') || @clock.call)
      end
      if @submit_handled && @submit_handled != @store.snapshot&.dig('last_submit_handled')
        out['review/submit'] = @store.submit.merge('want' => 'none', 'event' => 'COMMENT', 'body' => '')
      end
      out
    end

    def report(state, actions)
      lines = ["##{pr['number']} head #{state['head_sha'][0, 10]} (#{state['pr_state'].downcase}), viewer @#{state['viewer']}"]
      lines << "built at #{pr['head_sha'][0, 10]}: the head moved, rebuild the review data" if pr['head_sha'] != state['head_sha']
      lines << "pending review: #{state['pending_review'] ? "#{state['pending_review']['comment_count']} comments" : 'none'}"
      @done.each { lines << "applied #{describe(it)}" }
      actions.each { lines << "#{PRIVATE.include?(it['kind']) ? 'private' : 'PUBLIC '} #{describe(it)}" }
      lines << "parked (left out of your review): #{parked.join(', ')}" if parked.any?
      @problems.uniq.each { lines << "problem: #{it}" }
      hash = public_hash(actions)
      lines << "public actions need: --apply public --confirm #{hash}" if hash
      lines.join("\n")
    end

    def describe(action)
      return describe_reply(action) if action['assess']
      return describe_publish(action) if action['kind'] == 'publish_repro'

      where = action['path'] ? " #{action['path']}:#{action['line']}#{action['side'] == 'LEFT' ? ' (removed line)' : ''}#{action['subject_type'] == 'FILE' ? ' (file-level)' : ''}" : ''
      head = "#{action['kind']} #{action['finding'] || action['event']}#{where}"
      text = action['body'] ? "#{head}\n    #{action['body'].gsub("\n", "\n    ")}" : head
      action['kind'] == 'submit_review' && parked.any? ? "#{text}\n    leaves out parked: #{parked.join(', ')}" : text
    end

    def parked = @findings.select { |_, f| f['parked'] }.keys

    def describe_publish(action)
      indent = ->(text) { text.chomp.gsub("\n", "\n      ") }
      removal = action['removal'] ? "; the removal commit #{action['removal']['sha'][0, 10]} \"#{action['removal']['title']}\" goes beneath it" : ''
      ["publish_repro #{action['finding']}: push #{action['sha'][0, 10]} (on #{action['parent'][0, 10]}) to the new branch #{action['branch']}#{removal}",
       "    files: #{action['files'].join(', ')}",
       "    message:\n      #{indent.(action['message'])}",
       "    then the comment's repro block becomes:\n      #{indent.(action['block'])}"].join("\n")
    end

    def describe_reply(action)
      thread = @assess.dig(action['assess'], 'thread')
      comment = @assess.dig(action['assess'], 'comment')
      target = comment ? "@#{@top_level.find { it['key'] == comment }&.dig('author') || comment}" : @findings.dig(thread, 'subject') || thread || action['assess']
      head = {
        'post_comment' => "post a top-level comment on the pull request, replying to #{target}",
        'add_reply' => "reply in your review to #{target}",
        'update_reply' => "change your pending reply to #{target}",
        'remove_reply' => "take your pending reply to #{target} out of the review"
      }.fetch(action['kind'])
      action['body'] ? "#{head}\n    #{action['body'].gsub("\n", "\n    ")}" : head
    end
  end
end

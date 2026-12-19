require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'
require_relative '../build'
require_relative '../commands'

class PageBrowserTest < Minitest::Test
  SCRIPT = File.expand_path('browser/shell.cjs', __dir__)
  FILE = "a\nb\ntarget\nc\n".freeze

  class OnePrGitHub
    attr_reader :owner, :name

    def initialize
      @owner = 'acme'
      @name = 'shop'
    end

    def graphql(_query, **_variables) = { 'repository' => { 'pullRequest' => { 'headRefOid' => 'c2', 'timelineItems' => { 'nodes' => [] } } } }

    def rest(path)
      case path
      when 'pulls/7' then { 'title' => 'Shop fix', 'body' => '', 'html_url' => 'u', 'user' => { 'login' => 'me' }, 'base' => { 'sha' => 'b0', 'ref' => 'main' }, 'head' => { 'sha' => 'c2', 'ref' => 'topic' } }
      when %r{\Acompare/} then { 'merge_base_commit' => { 'sha' => 'b0' } }
      when 'commits/c1' then { 'files' => [file_json, lock_json] }
      when 'commits/c2' then { 'files' => [later_json] }
      end
    end

    def rest_all(path)
      return [file_json, lock_json, later_json] unless path.end_with?('/commits')

      [{ 'sha' => 'c1', 'commit' => { 'message' => "Charge once\n\nbody" }, 'author' => { 'login' => 'me' } },
       { 'sha' => 'c2', 'commit' => { 'message' => "Log the charge\n\nbody" }, 'author' => { 'login' => 'me' } }]
    end

    def text_at(_path, _ref) = FILE

    private

    def file_json = { 'filename' => 'app.rb', 'status' => 'modified', 'patch' => "@@ -1,3 +1,4 @@\n a\n b\n+target\n c", 'sha' => 'blob-c1' }
    def lock_json = { 'filename' => 'Gemfile.lock', 'status' => 'modified', 'patch' => "@@ -1,3 +1,4 @@\n a\n b\n+target\n c", 'sha' => 'blob-lock' }
    def later_json = { 'filename' => 'lib/log.rb', 'status' => 'added', 'patch' => "@@ -0,0 +1,4 @@\n+a\n+b\n+target\n+c", 'sha' => 'blob-log' }
  end

  FINDINGS = { 'pr' => { 'repo' => 'acme/shop', 'number' => 7 }, 'commits' => [],
               'findings' => [{ 'id' => 'f1', 'commit' => 'c1', 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified',
                                'file' => 'app.rb', 'line' => 3, 'subject' => 'charges twice', 'explanation' => 'd', 'impact' => 'charges twice',
                                'behavior_claim' => true, 'reproduction_steps' => '1. add two items',
                                'ask_starters' => ['Does this charge twice?', 'Which test covers it?'] }] }.freeze

  def self.fixture
    @fixture ||= begin
      dir = Dir.mktmpdir('page-browser')
      Minitest.after_run { FileUtils.remove_entry(dir) }
      built = GenerateReviewArtifact::Build.new(FINDINGS, OnePrGitHub.new, terms: []).run
      data = JSON.generate(built['review_data'])
      docs = built['docs'].map { |key, doc| { 'collection' => key.split('/', 2)[0], 'id' => key.split('/', 2)[1], 'data' => doc, 'version' => 1 } }
      docs.find { it['id'] == 'f1' }['data']['body'] = 'This charges the card twice.'
      docs << { 'collection' => 'findings', 'id' => 'gh-9', 'version' => 1,
                'data' => { 'id' => 'gh-9', 'source' => 'github', 'author' => 'ann', 'label' => 'comment', 'subject' => 'why b?', 'explanation' => '',
                            'file' => 'app.rb', 'line' => 2, 'commit' => 'c1', 'decision' => 'open', 'body' => 'why b?', 'url' => 'https://github.example/c/9' } }
      File.write(File.join(dir, 'index.html'), GenerateReviewArtifact::Commands.render_page(JSON.parse(data)))
      File.write(File.join(dir, 'review-data.json'), data)
      File.write(File.join(dir, 'docs.json'), JSON.generate(docs))
      dir
    end
  end

  def browser
    chromium = ENV.fetch('CHROMIUM', nil)
    core = ENV['PLAYWRIGHT_CORE'] || Open3.capture2('node', '-p', "require.resolve('playwright-core')", err: File::NULL).then { |out, status| status.success? ? File.dirname(out.strip) : nil }
    skip 'browser tests need Chromium and playwright-core: set CHROMIUM and PLAYWRIGHT_CORE' unless chromium && core
    [chromium, core]
  rescue Errno::ENOENT
    skip 'browser tests need node'
  end

  def run_scenario(name)
    chromium, core = browser
    out, err, status = Open3.capture3({ 'CHROMIUM' => chromium, 'PLAYWRIGHT_CORE' => core }, 'node', SCRIPT, self.class.fixture, name)
    assert status.success?, "#{name}: #{err}"
    JSON.parse(out)
  end

  def test_folding_either_column_survives_a_reload_and_unfolding_does_too
    result = run_scenario('fold')

    assert_equal 'shell', result['start']
    assert_equal 'shell lfold rfold', result['folded']
    assert_equal 'shell lfold rfold', result['afterReload']
    assert_equal 'shell', result['unfolded']
    assert_equal 'shell', result['unfoldedAfterReload']
    assert_empty result['errors']
  end

  def test_the_drawer_closes_on_escape_on_the_scrim_and_on_a_route_change
    result = run_scenario('drawer')

    refute result['start']
    assert_equal({ 'scrim' => true, 'expanded' => 'true' }, result['opened'])
    refute result['afterEscape']
    refute result['afterScrimClick']
    assert_equal({ 'scrim' => false, 'hash' => '#commit-1' }, result['afterRoute'])
    assert_empty result['errors']
  end

  def test_a_finding_says_who_found_it_for_one_source_too
    result = run_scenario('provenance')

    assert_equal ['found by security'], result['single']
    assert_equal ['found by security + tests'], result['several']
    assert_empty result['none']
    assert_empty result['errors']
  end

  def test_warnings_about_findings_collapse_into_one_row_per_reason_on_the_overview_only
    result = run_scenario('problems')
    reason = 'steps do not link the review app https://qa.example/'

    assert_equal [{ 'open' => false, 'summary' => "3 findings #{reason}", 'ids' => %w[#finding-f1 #finding-f2 #finding-f3] }], result['rows']
    assert_equal ['pushes: rate limited'], result['overviewBanners']
    assert result['opened']
    assert_equal({ 'warn' => 0, 'banners' => ['pushes: rate limited', reason] }, result['finding'])
    refute result['reopened'], 'an opened row closes when the page changes, its fold is in the address'
    assert_empty result['errors']
  end

  def test_every_fold_is_in_the_address_without_a_history_step_and_opens_cold
    result = run_scenario('foldAddress')
    base = '#finding-f4'

    assert_equal({ 'hash' => base, 'history' => result['start']['history'] }, result['start'])
    assert_equal "#{base}?open=details", result['details']['hash']
    assert_equal "#{base}?open=details,row:cause", result['row']['hash']
    assert_equal "#{base}?panel=repro&open=details,row:cause,shot:walk/s1", result['shot']['hash']
    assert_equal "#{base}?panel=repro&open=details,repro,row:cause,shot:walk/s1", result['repro']['hash']
    assert_equal "#{base}?panel=ask&open=asked,details,repro,row:cause,shot:walk/s1", result['asked']['hash']
    assert_equal "#{base}?panel=ask&open=details,repro,row:cause,shot:walk/s1", result['askedShut']['hash']
    assert_equal 1, %w[start details row shot repro asked askedShut].map { result[it]['history'] }.uniq.size, 'a fold added a history entry'
    assert_equal({ 'details' => true, 'row' => { 'expanded' => 'true', 'hidden' => false } }, result['coldMain'])
    assert_equal({ 'repro' => [true], 'shot' => true }, result['coldRepro'])
    assert_equal({ 'expanded' => 'true', 'hidden' => false }, result['coldAsk'])

    assert_equal '#review?open=ruled', result['ruled']['hash']
    assert_equal '#review?open=ruled,warn:odd%252C+100%2525+reason', result['warn']['hash']
    assert_equal 1, [result['review'], result['ruled'], result['warn']].map { it['history'] }.uniq.size
    assert_equal({ 'ruled' => [true], 'warn' => [{ 'open' => true, 'reason' => 'odd, 100% reason' }] }, result['coldReview'])
    assert_equal [false], result['closedAfterRoute'].uniq, 'a fold closes when the page changes'

    assert_equal '#commit-1?shut=msg', result['shut']['hash']
    refute result['coldShut'], 'the commit message stays shut on a cold load'
    assert_equal '#commit-1', result['unshut']['hash']
    assert_empty result['errors']
  end

  def test_hiding_what_came_in_from_main_is_the_default_and_main_show_is_in_the_address
    result = run_scenario('foldAddressMain')

    assert result['start']['hidden']
    refute_includes result['start']['hash'], 'main='
    assert_match(/\?main=show\z/, result['shown']['hash'])
    refute result['shown']['hidden']
    assert_equal result['start']['history'], result['shown']['history']
    assert_equal [result['shown']['hash'], false, false], result['cold'].values_at('hash', 'checked', 'hidden')
    assert result['hiddenAgain']['hidden']
    refute_includes result['hiddenAgain']['hash'], 'main='
    assert_empty result['errors']
  end

  def test_a_relation_key_with_a_comma_and_a_percent_sign_survives_the_address
    result = run_scenario('foldAddressRelated')

    assert_match(/open=why:/, result['why']['hash'])
    assert_includes result['why']['hash'], 'odd%252C100%2525.rb'
    assert_match(/open=[^&]*why-js/, result['js']['hash'])
    assert_match(/open=[^&]*why-gems/, result['gems']['hash'])
    assert_equal 1, [result['start'], result['why'], result['js'], result['gems']].map { it['history'] }.uniq.size
    assert_equal({ 'hash' => result['gems']['hash'], 'why' => true, 'expanded' => 'true', 'js' => true, 'gems' => true }, result['cold'])
    refute_includes result['whyShut']['hash'], 'odd'
    assert_empty result['errors']
  end

  def test_the_file_filter_is_in_the_address_on_every_keystroke_and_keeps_the_caret
    result = run_scenario('foldAddressFind')

    assert_equal %w[o or ord ords ordsh], result['hashes'].map { it['value'] }
    result['hashes'].each do |step|
      assert_equal "#commit-1?q=#{step['value']}", step['hash']
      assert_equal ['ov-find-c1', true], step.values_at('focused', 'caretAtEnd')
    end
    assert_equal 1, result['hashes'].map { it['history'] }.uniq.size
    assert_equal({ 'value' => 'ordsh', 'rows' => 1, 'side' => 0 }, result['cold'], 'the left column has no file list or file box')
    refute_includes result['cleared']['hash'], 'q='
    assert_equal 8, result['cleared']['rows']
    assert_empty result['errors']
  end

  def test_folds_on_a_phone_live_in_the_address_and_open_cold
    result = run_scenario('foldAddressPhone')

    assert_equal ['#finding-f4?open=details', '#finding-f4?open=details,row:cause', '#finding-f4?open=details,row:cause,row:repro',
                  '#finding-f4?open=details,row:cause,row:repro,shot:walk/s1', '#finding-f4?open=details,repro,row:cause,row:repro,shot:walk/s1'],
                 result.values_at('details', 'cause', 'repro', 'shot', 'spec').map { it['hash'] }
    assert_equal 1, result.values_at('start', 'details', 'cause', 'repro', 'shot', 'spec').map { it['history'] }.uniq.size
    assert_equal({ 'hash' => result['spec']['hash'], 'details' => true, 'rows' => { 'f-row-repro' => ['true', false], 'f-row-cause' => ['true', false] }, 'inner' => [true, true] },
                 result['coldFinding'])

    assert_equal ['#finding-f4/ask', '#finding-f4/ask?open=asked'], result.values_at('ask', 'asked').map { it['hash'] }
    assert_equal result['ask']['history'], result['asked']['history']
    assert_equal({ 'hash' => '#finding-f4/ask?open=asked', 'title' => 'Ask Claude', 'expanded' => 'true', 'hidden' => false }, result['coldAsk'])

    assert_equal '#review?open=ruled,warn:odd%252C+100%2525+reason', result['warn']['hash']
    assert_equal result['review']['history'], result['warn']['history']
    assert_equal({ 'hash' => result['warn']['hash'], 'ruled' => [true], 'warn' => [true] }, result['coldReview'])

    assert_equal '#commit-1?shut=msg', result['shut']['hash']
    assert_equal result['commit']['history'], result['shut']['history']
    assert_equal({ 'hash' => '#commit-1?shut=msg', 'open' => false }, result['coldShut'])

    related = '#commit-1/file-1?tab=related&view=list&scope=all&open='
    key = 'why:out%7CCalls%7Clib/odd%252C100%2525.rb%7C2'
    assert_equal ["#{related}#{key}", "#{related}why-gems,why-js,#{key}"], result.values_at('why', 'gems').map { it['hash'] }
    assert_equal 1, result.values_at('file', 'why', 'gems').map { it['history'] }.uniq.size
    assert_equal({ 'JavaScript links: text search only' => 'true', 'Gem code: not used' => 'true', 'guess' => 'true' }, result['coldFile']['tags'])
    assert_equal result['gems']['hash'], result['coldFile']['hash']
    assert_empty result['errors']
  end

  def test_a_starter_question_fills_the_ask_box_without_sending
    result = run_scenario('starters')

    assert_equal ['Does this charge twice?', 'Which test covers it?'], result['chips']
    assert_equal ['Which test covers it?', 'fq-f1'], result.values_at('box', 'focused')
    assert_equal 0, result['writes']
    assert_empty result['errors']
  end

  def test_ask_claude_has_its_own_screen_on_a_phone_and_the_panel_tab_elsewhere
    result = run_scenario('phoneAsk')

    refute result['inlineBox'], 'a phone finding still has the Ask box inline'
    assert_equal({ 'hash' => '#finding-f1/ask', 'title' => 'Ask Claude', 'back' => '#finding-f1', 'tiles' => false }, result['screen'])
    assert_equal '#finding-f1', result['backTo']
    assert_equal({ 'hash' => '#finding-f1?panel=ask', 'inPanel' => true }, result['wide'])
    assert_equal({ 'hash' => '#finding-f1/ask?ask=new', 'title' => 'Ask Claude' }, result['fromWide'])
    assert_empty result['errors']
  end

  def test_a_hard_wrapped_commit_message_shows_each_paragraph_as_one_line
    result = run_scenario('commitMessage')

    assert_equal "This body was hard wrapped at about seventy two columns so that the last word of a line is alone on the next line of the column that is narrower than that.\n\n- a list item\n  kept\n\nCo-authored-by: A <a@x>", result['text']
    assert_empty result['errors']
  end

  def test_only_a_phone_shows_previous_and_next_commit_on_the_commit_page
    result = run_scenario('commitBar')

    assert_empty result['dock']
    assert_empty result['inline']
    assert_equal ['topbar Previous commit', 'topbar Next commit'], result['phone']
    assert_equal({ 'first' => [], 'nextLinks' => 1, 'last' => ['#commit-1'] }, result['dockRows'])
    assert_equal({ 'first' => [], 'nextLinks' => 1, 'last' => ['#commit-1'] }, result['inlineRows'])
    assert_equal({ 'first' => ['#commit-2'], 'nextLinks' => 1, 'last' => ['#commit-1', '#review'] }, result['phoneRows'])
    assert_empty result['errors']
  end

  def test_an_external_finding_on_a_phone_shows_github_and_no_arrows
    result = run_scenario('externalBar')

    assert_equal({ 'arrows' => [], 'out' => 'https://github.example/c/9' }, result['phoneExternal'])
    assert_equal ['Back to the commit', 'Next finding'], result['phoneOwn']
    assert_equal ['Previous finding', 'Next commit'], result['wideExternal']
    assert_empty result['errors']
  end

  def test_the_phone_bar_links_your_review_with_the_decided_count
    result = run_scenario('phoneReview')

    assert_equal({ 'label' => 'Your review, 0 of 1 decided', 'text' => '0/1', 'href' => '#review', 'current' => nil, 'tall' => true, 'inside' => true }, result['onFinding'])
    assert_equal 'Your review, 1 of 1 decided', result['afterDecision']
    assert_equal 'page', result['onReview']
    assert_empty result['errors']
  end

  def test_the_tile_bar_writes_each_decision_and_swaps_its_tiles
    result = run_scenario('tiles')

    assert_equal %w[Dismiss Park Ask Finalize Edit], result['start']
    assert result['lastInMain'], 'the tile bar is the last item of the centre'
    refute result['coversCard'], 'the tile bar covers the last card'
    assert_equal %w[findings f1 dropped], result['dismiss']['write'].values_at('collection', 'id').push(result['dismiss']['write']['data']['decision'])
    assert_equal ['Restore', 'Park (disabled)', 'Ask', 'Finalize (disabled)', 'Edit'], result['dismiss']['tiles']
    assert_equal 'open', result['restore']['write']['data']['decision']
    assert_equal true, result['park']['write']['data']['parked']
    assert_equal 'Un-park', result['park']['tiles'][1]
    assert_equal [true, 'approved'], result['finalize']['write']['data'].values_at('finalized', 'decision')
    assert_includes result['finalize']['tiles'], 'Unfinalize'
    assert_empty result['errors']
  end

  def test_the_read_mark_counts_files_marks_them_viewed_and_skips_generated_ones
    result = run_scenario('read')

    assert_equal({ 'chips' => 0, 'eyes' => 0 }, result['beforeDocs'])
    %w[wide phone].each do |key|
      assert_equal [{ 'text' => '0/1', 'cls' => 'ychip' }] * 2, result[key]['chips'].compact, key
      assert_match(/viewed 0 of 1 counted\z/, result[key]['files'], key)
      assert_equal ['yeye', 'yeye na'], result[key]['eyes'].map(&:first), key
      assert_match(/\ALockfile .* not counted\z/, result[key]['eyes'][1][1], key)
    end
    assert_equal 'Mark all 1 viewed', result['bulkLabel']
    assert_equal [%w[set app.rb c1]], result['bulkWrites']
    assert_equal 'Read', result['tile']
    assert_match(/viewed 1 of 1 counted\z/, result['files'])
    assert_equal [{ 'text' => 'Read', 'cls' => 'ychip full' }, { 'text' => '0/1', 'cls' => 'ychip' }], result['chipsAfter'].compact
    assert_equal({ 'write' => [['delete', true]], 'tile' => 'Mark read' }, result['unread'])
    assert_empty result['errors']
  end

  def test_the_left_panel_rows_carry_each_commit_status
    result = run_scenario('leftStatus')

    assert_equal ['cs start', '1', '0/1', 2, nil], result['start'][0].values_at('badge', 'text', 'read', 'marks', 'changed')
    assert_equal ['cs ring unread', '', '0/1', 0], result['start'][1].values_at('badge', 'text', 'read', 'marks')
    refute result['asksLine']
    assert_equal ['cs ring unread', 'page'], result['openRow'][1].values_at('badge', 'current')
    assert_equal ['cs done', 'Read', 0], result['afterRead'][1].values_at('badge', 'read', 'marks')
    assert_equal ['cs ring question', 'Read', 1], result['question'][1].values_at('badge', 'read', 'marks')
    assert_equal '1 file changed since you read it', result['changed']
    assert_empty result['errors']
  end

  def test_a_narrow_overview_has_a_commits_bar_that_opens_the_panel
    result = run_scenario('commitsBar')

    assert_equal 'none', result['1440']['bar']['display']
    %w[1100 390].each do |width|
      r = result[width]
      assert_equal 'Commits · 0 of 2 done', r['bar']['text'], width
      assert_equal ['cdot start', 'cdot unread'], r['bar']['dots'], width
      assert_equal ['cs start', 'cs ring unread'], r['drawer'], width
      assert r['visible'], width
    end
    assert_empty result['errors']
  end

  def test_files_that_are_not_counted_list_last_and_next_file_follows_the_list
    result = run_scenario('fileOrder')

    assert_equal ['app.rb', result['cassette'], 'Gemfile.lock'], result['list']
    assert_equal 'Next file: charges_once.yml', result['nextAfterFirst']
    assert_nil result['nextAfterLast']
    assert_empty result['errors']
  end

  def test_approving_with_unread_commits_warns_and_copies_the_same_prompt
    result = run_scenario('approve')

    assert_match(/read 2 of 2 commits\z/, result['approve']['warn'])
    assert_equal ['#commit-1', 'Copy prompt: Approve anyway'], result['approve'].values_at('open', 'post')
    %w[comment block allRead].each do |key|
      assert_nil result[key]['warn'], key
      refute_includes result[key]['post'], 'Approve anyway', key
    end
    assert_equal result['postPrompt'], result['anywayPrompt']
    assert_includes result['anywayPrompt'], 'as an approval with 0 comments and 0 replies.'
    assert_empty result['errors']
  end

  def test_left_column_chips_judge_a_commit_by_its_lines_and_message_not_its_sha
    result = run_scenario('newChips')

    assert_equal [['Part one', []], ['Keep', []], ['Order', []], ['Reword', ['message changed']], ['Edit', ['1 file changed · +2 −1']], ['Legacy', []], ['Brand new', ['2 new lines']]],
                 result['rows'].map { it.values_at('title', 'chips') }
    assert_empty result['errors']
  end

  def test_a_file_viewed_before_a_push_is_tagged_everywhere_until_viewed_again
    result = run_scenario('changed')

    assert_equal '1 file changed since you read it', result['review']['row']
    assert_equal({ 'row' => '1 file changed since you read it', 'list' => ['Changed since you viewed'], 'head' => 'Changed since you viewed' }, result['commit'])
    refute result['panelViewed'], 'the docked panel has no Viewed box: the eye in the file list is the control'
    assert_equal({ 'row' => nil, 'list' => [], 'head' => nil, 'write' => [%w[set app.rb c1]] }, result['ticked'])
    assert_nil result['reviewTicked']['row']
    assert_equal 'Changed since you viewed', result['phone']['head']
    assert_nil result['phoneTicked']['head']
    assert_empty result['errors']
  end

  def test_the_finding_page_keeps_its_panel_tab_code_file_thread_and_composer_in_the_address
    result = run_scenario('findingAddress')

    assert_equal({ 'hash' => '#finding-f1?panel=code&code=c1/app.rb:3&diff=whole', 'tab' => 'Code', 'path' => 'app.rb', 'pressed' => ['Whole file'], 'marked' => ['3'] }, result['codeCold'])
    assert_equal({ 'tab' => 'Code', 'pressed' => ['Around the reference'] }, result['codeAround'])
    assert_equal({ 'hash' => '#finding-f1?panel=code&code=c1/app.rb:3&diff=whole', 'pressed' => ['Whole file'] }, result['codeWhole'])
    assert_equal({ 'tab' => 'Code', 'card' => false }, result['codeUnknown'])
    assert_equal({ 'hash' => '#finding-f1?panel=ask', 'tab' => 'Ask Claude', 'inPanel' => true }, result['ask'])
    assert_equal 'Ask Claude', result['thread']['tab']
    assert_includes result['thread']['text'], 'Answer to first question'
    assert_includes result['newest'], 'Answer to second question'
    refute result['fresh'], 'ask=new shows no conversation'
    assert_equal '#finding-f1?panel=ask&ask=tq2', result['pickedThread']['hash']
    assert_includes result['pickedThread']['text'], 'Answer to second question'
    assert_includes result['preview']['heading'], 'GitHub preview'
    refute result['preview']['field']
    assert_includes result['preview']['shown'], 'This charges the card twice.'
    assert_equal({ 'field' => false, 'opener' => true }, result['shut'])
    assert_equal({ 'hash' => '#finding-f1?compose=edit', 'field' => true, 'tiles' => ['Dismiss', 'Park', 'Ask'] }, result['reopened'])
    assert_equal [['code', '#finding-f1?panel=code', 0], ['repro', '#finding-f1?panel=repro', 0], ['ask', '#finding-f1?panel=ask', 0], ['diff', '#finding-f1', 0],
                  ['preview', '#finding-f1?compose=preview', 0], ['edit', '#finding-f1?compose=edit', 0], ['shut', '#finding-f1?compose=shut', 0], ['write', '#finding-f1?compose=edit', 0]],
                 result['steps'].map { it.values_at('name', 'hash', 'delta') }
    assert_empty result['errors']
  end

  def test_the_main_diffs_line_selection_is_in_the_address_and_opens_the_fold_around_it
    result = run_scenario('lineAddress')

    ids = ->(from, to) { (from..to).map { "ln-cc1-app.rb-#{it}" } }
    base = '#commit-1/file-1'
    { 'wideCold' => 'wide', 'phoneCold' => 'phone' }.each do |key, width|
      cold = result[key]
      assert_equal "#{base}?sel=R16-20", cold['hash'], width
      assert_equal ids.(16, 20), cold['selected'], width
      assert_equal 'ln-cc1-app.rb-16', cold['focus'], width
      refute_includes cold['folds'], 14, "#{width}: the fold around the selection stayed shut"
      assert_includes cold['folds'], 35, "#{width}: an unrelated fold was opened"
      assert_empty cold['keys'], width
    end
    refute_equal 'ln-cc1-app.rb-16', result['wideRerender']['focus'], 'a later render pulled focus back to the selection'
    assert_equal ids.(16, 20), result['wideRerender']['selected']
    assert_equal({ 'hash' => base, 'selected' => [] }, result['wideClear'].slice('hash', 'selected'))
    assert_equal({ 'hash' => "#{base}?sel=R8", 'selected' => ids.(8, 8) }, result['wideClick'].slice('hash', 'selected'))
    assert_equal({ 'hash' => "#{base}?sel=R8-12", 'selected' => ids.(8, 12) }, result['wideShift'].slice('hash', 'selected'))
    assert_equal({ 'hash' => base, 'selected' => [] }, result['wideSame'].slice('hash', 'selected'))
    assert_equal({ 'hash' => '#commit-1/file-3', 'selected' => [] }, result['widePick'].slice('hash', 'selected'))
    assert_equal 1, %w[wideCold wideRerender wideClear wideClick wideShift wideSame widePick].map { result[it]['history'] }.uniq.size, 'a selection added a history entry'
    assert_equal 1, %w[phoneCold phoneClick phoneShift phoneClear].map { result[it]['history'] }.uniq.size, 'a phone selection added a history entry'
    assert_equal({ 'hash' => "#{base}?sel=R8", 'selected' => ids.(8, 8) }, result['phoneClick'].slice('hash', 'selected'))
    assert_equal({ 'hash' => "#{base}?sel=R8-12", 'selected' => ids.(8, 12) }, result['phoneShift'].slice('hash', 'selected'))
    assert_equal({ 'hash' => base, 'selected' => [] }, result['phoneClear'].slice('hash', 'selected'))
    assert_equal({ 'hash' => "#{base}?sel=R8-9", 'selected' => ids.(8, 9), 'focus' => 'ln-cc1-app.rb-8' }, result['hashChange'].slice('hash', 'selected', 'focus'))
    assert_equal({ 'hash' => base, 'selected' => [] }, result['hashCleared'].slice('hash', 'selected'))
    assert_equal({ 'hash' => "#{base}?sel=L10", 'selected' => %w[lo-cc1-app.rb-10], 'focus' => 'lo-cc1-app.rb-10' }, result['oldCold'].slice('hash', 'selected', 'focus'))
    assert_equal({ 'hash' => base, 'selected' => [] }, result['wideOld']['cleared'].slice('hash', 'selected'))
    assert_equal({ 'hash' => "#{base}?sel=L10", 'selected' => %w[lo-cc1-app.rb-10] }, result['wideOld']['picked'].slice('hash', 'selected'))
    %w[outside nonsense].each do |key|
      assert_equal [[], false], result[key].values_at('selected', 'bar'), key
    end
    assert_equal ids.(16, 20), result['filesCold']['selected']
    assert_equal 'ln-cc1-app.rb-16', result['filesCold']['focus']
    assert_equal '#commit-1/file-1/full?sel=R16-20&layout=split', result['filesCold']['hash']
    assert_empty result['errors']
  end

  def test_the_main_diffs_changes_and_whole_file_view_is_in_the_address_and_other_cards_keep_theirs_local
    result = run_scenario('diffAddress')

    assert_equal({ 'hash' => '#commit-1/file-1', 'pressed' => ['Changes'] }, result['start'].slice('hash', 'pressed'))
    assert_equal({ 'hash' => '#commit-1/file-1?diff=whole', 'pressed' => ['Whole file'], 'keys' => [] }, result['whole'].slice('hash', 'pressed', 'keys'))
    assert_equal({ 'hash' => '#commit-1/file-1?diff=whole', 'pressed' => ['Whole file'], 'keys' => [] }, result['cold'].slice('hash', 'pressed', 'keys'))
    assert_equal({ 'hash' => '#commit-1/file-1', 'pressed' => ['Changes'] }, result['changes'].slice('hash', 'pressed'))
    assert_equal 1, [result['start'], result['whole']].map { it['history'] }.uniq.size, 'a click added a history entry'
    assert_equal result['pushStart']['hash'], result['push']['hash'], 'a push card toggle wrote the address'
    assert_equal result['pushStart']['history'], result['push']['history']
    assert_includes result['push']['pressed'], 'Whole file'
    assert_equal({ 'hash' => '#finding-f1', 'pressed' => ['Changes'] }, result['findingStart'].slice('hash', 'pressed'))
    assert_equal({ 'hash' => '#finding-f1?diff=whole', 'pressed' => ['Whole file'] }, result['finding'].slice('hash', 'pressed'))
    assert_equal result['findingStart']['history'], result['finding']['history']
    assert_equal({ 'hash' => '#finding-f1?diff=whole', 'pressed' => ['Whole file'] }, result['findingCold'].slice('hash', 'pressed'))
    assert_equal({ 'hash' => '#finding-f1', 'pressed' => ['Changes'] }, result['findingChanges'].slice('hash', 'pressed'))
    assert_empty result['errors']
  end

  def test_the_files_views_layout_is_in_the_address_and_the_saved_choice_is_only_its_default
    result = run_scenario('layoutAddress')

    assert_equal({ 'hash' => '#commit-1/file-1/full?layout=unified', 'split' => false, 'pressed' => %w[layout-unified], 'stored' => 'split' }, result['linked'].slice('hash', 'split', 'pressed', 'stored'))
    assert_equal({ 'hash' => '#commit-1/file-1/full?layout=unified', 'split' => false, 'pressed' => %w[layout-unified], 'stored' => 'unified' }, result['seeded'].slice('hash', 'split', 'pressed', 'stored'))
    assert_equal({ 'hash' => '#commit-1/file-1/full?layout=split', 'split' => true, 'stored' => nil }, result['dflt'].slice('hash', 'split', 'stored'))
    assert_equal({ 'hash' => '#commit-1/file-1/full?layout=unified', 'split' => false, 'stored' => 'unified' }, result['clicked'].slice('hash', 'split', 'stored'))
    assert_equal({ 'hash' => '#commit-1/file-1/full?layout=split', 'split' => true, 'stored' => 'split' }, result['back'].slice('hash', 'split', 'stored'))
    assert_equal 1, %w[linked seeded dflt clicked back].map { result[it]['history'] }.uniq.size, 'seeding or a click added a history entry'
    assert_equal '#commit-1/file-1', result['docked']['hash']
    assert_equal '#commit-1/file-3/full?layout=unified', result['picked']['hash']
    assert_empty result['errors']
  end

  def test_the_eye_on_a_file_row_marks_it_viewed_and_unviewed_without_opening_it
    result = run_scenario('eye')

    assert_equal({ 'pressed' => 'false', 'label' => 'Viewed app.rb', 'cls' => 'yeye' }, result['start'])
    assert_equal({ 'pressed' => 'true', 'label' => 'Viewed app.rb', 'cls' => 'yeye on', 'current' => 'true' }, result['on'])
    assert_operator result['codeWhileViewed'], :>, 0, 'a viewed file keeps its diff in the panel'
    assert_equal 'false', result['off']['pressed']
    assert_equal [['set', 'app.rb'], ['delete', nil]], result['writes']
    assert_empty result['errors']
  end

  def test_the_commit_file_list_filters_by_a_fuzzy_match_on_the_path
    result = run_scenario('commitFind')

    assert_equal 8, result['start']
    assert_equal ['app/views/orders/show.html.erb'], result['typed']['files']
    assert_equal ['cf-4'], result['typed']['ids']
    assert_equal 'ov-find', result['typed']['focused']
    assert_match(/\AFiles · 8/, result['typed']['heading'])
    assert_equal({ 'files' => [], 'note' => 'No file matches.' }, result['none'])
    assert_equal 8, result['cleared']
    refute result['fewFiles'], 'a commit with one file shows no search box'
    assert_empty result['errors']
  end

  def test_folding_the_left_column_gives_its_space_to_the_other_two_in_proportion
    result = run_scenario('foldShare')

    start, folded = result.values_at('start', 'folded')
    freed = start['left'] - 36
    assert_in_delta start['right'] + (freed * start['right'].to_f / (start['right'] + start['main'])), folded['right'], 2
    assert_in_delta start['main'] + (freed * start['main'].to_f / (start['right'] + start['main'])), folded['main'], 2
    assert_equal start.slice('right', 'main'), result['unfolded'].slice('right', 'main')
    assert_empty result['errors']
  end

  def test_dragging_a_grip_resizes_its_column_keeps_it_on_reload_and_resets_on_double_click
    result = run_scenario('resize')

    start = result['start']
    assert_equal [['grip lgrip', 'separator', start['left'].to_s], ['grip rgrip', 'separator', start['right'].to_s]], result['grips']
    assert_in_delta start['left'] + 100, result['dragged']['left'], 2
    assert_in_delta start['right'] + 150, result['dragged']['right'], 2
    assert_equal result['dragged'], result['reloaded']
    assert_operator result['clamped']['main'], :>=, 359
    assert_equal result['clamped']['left'] - 16, result['key']['left']
    assert_equal start.slice('left', 'right'), result['reset'].slice('left', 'right')
    assert result['wrap'], 'the docked panel has a Wrap long lines box'
    assert result['wrapped']
    assert_equal ['grip rgrip'], result['mid']
    assert_empty result['narrow']
    assert_empty result['errors']
  end

  def test_a_question_row_in_the_left_column_opens_its_answer
    result = run_scenario('askRows')

    assert_equal({ 'hash' => '#commit-1', 'inPanel' => true, 'visible' => true, 'text' => true }, result['line'])
    assert_equal '#finding-f1?panel=ask&ask=tq1', result['finding']['hash']
    assert_match(/Ask Claude/, result['finding']['tab'])
    assert result['finding']['answer'], 'the Ask Claude tab shows the answer'
    assert_empty result['errors']
  end

  def test_an_outdated_answered_question_opens_from_the_left_column_and_resolves
    result = run_scenario('outdatedAsk')

    assert result['sideBefore'].any? { it.include?('outdated') }, result['sideBefore'].inspect
    assert_equal({ 'inOutdatedCard' => true, 'answer' => true }, result['card'])
    assert_equal 'resolved', result['write']['data']['status']
    assert_empty result['errors']
  end

  def test_finding_row_in_the_side_list_shows_an_icon_while_a_question_waits_for_claude
    result = run_scenario('sideAsk')

    assert_empty result['before'], 'no icon before a question is asked'
    assert_equal ['Your question: waiting for Claude'], result['after']
    assert_equal 0, result['others'], 'other findings stay unmarked'
    assert_empty result['errors']
  end

  def test_change_and_ask_buttons_replace_the_round_arrow_and_mark_the_message
    result = run_scenario('askChange')
    dock, phone = result.values_at('dock', 'phone')

    refute dock['send'], 'the round arrow is gone'
    assert_equal %w[held:true ask:false change:false], dock['filledButtons'], 'a draft shows Ask and Change'
    assert_equal 'Change', dock['chip']
    assert_equal 'Waiting for Claude to make the change', dock['note']
    assert_equal 'change', dock['changeWrite']['data']['messages'].last['mode']
    assert_includes dock['changePrompt'], 'Make these changes:'
    refute_includes dock['changePrompt'], 'Answer these'
    refute dock['askWrite']['data']['messages'].last.key?('mode')
    assert_includes dock['mixedPrompt'], 'Answer these (do not change code):'
    assert_includes dock['mixedPrompt'], 'Make these changes:'
    assert_equal 0, dock['sideways']
    assert_equal 0, phone['sideways']
    assert_equal %w[held:true ask:false change:false], phone['filledButtons']
    assert_empty dock['errors'] + phone['errors']
  end

  def test_rounds_that_wrote_no_reply_leave_one_reply_box_on_a_thread
    result = run_scenario('roundReplies')

    assert_equal %w[rep-r3-0], result['empty']
    assert_equal %w[rep-r2-0 rep-r3-0], result['drafted']
    assert_empty result['errors']
  end

  def test_a_reply_has_a_github_preview_that_toggles_back_to_the_text
    result = run_scenario('replyPreview')

    assert_equal 'false', result['before']
    assert_equal 'true', result['pressed']
    assert_equal 'bold', result['strong']
    assert_equal 'code', result['code']
    refute result['textarea']
    assert_equal 'false', result['after']
    assert_equal '**bold** and `code`', result['restored']
    assert_empty result['errors']
  end

  def test_a_finding_on_a_file_the_pr_does_not_change_shows_its_text_from_a_linked_blob
    result = run_scenario('unchangedFile')

    shown = { 'head' => 'This PR doesn’t change this file', 'empty' => nil, 'lines' => %w[1 2* 3], 'text' => %w[1one 2two 3three] }
    assert_equal shown, result['fu1']
    assert_equal shown, result['fu2']
    missing = { 'head' => nil, 'empty' => 'This file’s text is not in the review data (binary, too large, or removed).', 'lines' => [], 'text' => [] }
    assert_equal missing, result['fu3']
    assert_equal missing, result['fu4']
    assert_empty result['errors']
  end

  def test_a_reply_preview_lives_in_the_address_and_opens_cold
    result = run_scenario('replyPreviewAddress')

    assert_equal ['#finding-gh-9?preview=reply-gh-9-1', '#finding-gh-9'], result.values_at('findingOn', 'findingOff').map { it['hash'] }
    assert_equal 1, result.values_at('finding', 'findingOn', 'findingOff').map { it['history'] }.uniq.size
    assert_equal({ 'hash' => '#finding-gh-9?preview=reply-gh-9-1', 'pressed' => ['true'], 'boxes' => [], 'strong' => ['bold'] }, result['findingCold'])

    assert_equal ['#round-2?preview=r2-1', '#round-2?preview=r2-1,r2-2'], result.values_at('roundFirst', 'roundBoth').map { it['hash'] }
    assert_equal 1, [*result.values_at('round', 'roundFirst', 'roundBoth').map { it['history'] }, result['roundSecondHistory']].uniq.size
    assert_equal({ 'hash' => '#round-2?preview=r2-1,r2-2', 'pressed' => %w[true true], 'boxes' => [], 'strong' => %w[first second] }, result['roundCold'])
    assert_equal({ 'hash' => '#round-2?preview=r2-2', 'pressed' => %w[false true], 'boxes' => ['rep-r2-1'], 'strong' => ['second'] }, result['roundSecond'])
    assert_empty result['errors']
  end

  def test_a_reply_finalizes_locks_and_unfinalizes_like_a_comment
    result = run_scenario('replyFinalize')

    assert_equal 'Finalized · in your review', result['finalized']['pill']
    refute result['finalized']['textarea']
    assert result['finalized']['strong']
    assert_includes result['finalized']['buttons'], 'Unfinalize'
    assert_includes result['finalized']['buttons'], 'Drop'
    assert_equal({ 'reply_finalized' => true, 'reply_decision' => 'approved' }, result['finalizeWrite'].slice('reply_finalized', 'reply_decision'))
    assert_match(/\A\d{4}-/, result['finalizeWrite']['reply_finalized_at'])
    assert result['unfinalized']['textarea']
    assert_includes result['unfinalized']['buttons'], 'Finalize'
    assert_equal({ 'reply_finalized' => false, 'reply_finalized_at' => nil }, result['unfinalizeWrite'])
    assert_equal({ 'reply_decision' => 'dropped', 'reply_finalized' => false, 'reply_finalized_at' => nil }, result['dropWrite'])
    assert_equal 0, result['finalized']['orphanLabels']
    assert_equal 0, result['unfinalized']['orphanLabels']
    assert_equal({ 'disabled' => true, 'title' => 'Write the reply first' }, result['emptyDisabled'])
    assert_empty result['errors']
  end

  def test_finalizing_a_reply_clears_the_to_check_and_draft_chips_of_its_commit_row
    result = run_scenario('replyFinalizeSettles')

    assert_includes result['before']['chips'], '1 to check'
    assert_includes result['before']['chips'], '1 draft not posted'
    refute_includes result['after']['chips'], '1 to check'
    refute_includes result['after']['chips'], '1 draft not posted'
    assert_includes result['ownDraft'], '1 draft not posted'
    refute_includes result['ownFinalized'], '1 draft not posted'
    assert_empty result['errors']
  end

  def test_top_level_comments_hold_reply_drafts_that_post_on_their_own_and_count_as_drafts
    result = run_scenario('topLevelReplies')

    assert_equal %w[@alex @sam], result['order']
    assert_equal 'cart', result['bold']
    assert result['draftBox']
    assert_equal 'Post on sync', result['approveLabel']
    refute result['samBoxVisible']
    assert_equal 'rep-reply-review-55-1', result['focus']
    assert_equal({ 'op' => 'set', 'data' => { 'comment' => 'review-55', 'reply_body' => 'Thanks', 'reply_decision' => 'open' } }, result['newWrite'])
    assert_equal 'Posts on sync, after you confirm', result['approvedPill']
    assert_equal [false], result['postEnabledBefore']
    assert_equal [true], result['postEnabled']
    assert_match(/\A1 top-level reply posts on the pull request\./, result['countLine'])
    assert_equal({ 'reply_decision' => 'approved' }, result['approveWrite'])
    assert_includes result['blocks'], 'Top-level replies · 1'
    refute(result['blocks'].any? { it.start_with?('Replies') })
    assert_equal ['Reply to @alex · Added a cart step'], result['topRow']
    assert_equal ['Drafts · 3'], result['drafts']
    assert_equal ['Reply to @alex top-level reply · Posts on sync, after you confirm · Added a cart step', 'Reply to @sam top-level reply · Draft · Thanks'], result['draftRows']
    assert_empty result['errors']
  end

  def test_a_reply_written_on_the_page_links_to_its_finding_in_your_review
    result = run_scenario('reviewReplies')

    assert_equal({ 'text' => 'Reply to @ann', 'href' => '#finding-gh-9' }, result['page'])
    assert_equal({ 'text' => 'Round 2', 'href' => '#round-2' }, result['round'])
    assert_equal '#finding-gh-9', result['hash']
    assert_empty result['errors']
  end

  def test_an_unchecked_round_says_its_specs_were_not_checked_even_with_the_stack_up
    result = run_scenario('uncheckedRound')

    assert_equal 'Round 4 · specs not checked', result['title']
    assert_includes result['banners'], 'Specs were not checked for this round. Round specs could not check them.'
    refute_includes result['banners'], 'Specs ran for this round.'
    assert_empty result['errors']
  end

  def test_a_ran_round_with_no_spec_says_none_applied_and_not_static
    result = run_scenario('ranRoundNoSpec')

    assert_equal 'Round 5 · no spec applied', result['title']
    assert_includes result['banners'], 'Specs were ready, but no spec covers the new code, so none ran this round.'
    refute(result['banners'].any? { it.start_with?('Static round') })
    assert_empty result['errors']
  end

  def test_the_related_tab_shows_only_when_the_analyser_ran_and_says_what_it_found
    result = run_scenario('relatedSource')

    assert_nil result['regex']
    assert_nil result['none']
    refute result['regexBar'] || result['noneBar'] || result['regexFold'] || result['noneFold'], 'a tab bar or fold shows without the analyser'
    assert_equal 'Related 1', result['clean']
    assert_equal 'Related 1', result['partial']
    assert_match(/3 files only partly read/, result['partialPane'])
    refute_match(/partly read/, result['cleanPane'])
    assert_equal 'Related 0', result['empty']
    assert_match(/Nothing the analyser found relates to this file\./, result['emptyPane'])
    assert_equal ['DIV', 'BUTTON'], result['rows'].map { it['tag'] }
    assert_match(/app\.yml/, result['rows'][0]['text'])
    assert_empty %w[regex partial clean none empty].flat_map { result["#{it}Errors"] }
  end

  def test_a_failed_javascript_analyser_shows_a_note_that_a_tap_opens_to_the_reason
    result = run_scenario('relatedJsFailed')

    assert_equal({ 'text' => 'JavaScript links: text search only', 'expanded' => 'false', 'tall' => true }, result['failed'])
    refute result['failedBefore']
    assert_equal 'The JavaScript analyser did not run: timed out after 120 s', result['failedDetail']
    assert_equal 'true', result['failedAfter']
    refute result['failedClosed']
    assert_nil result['ok']
    refute result['failedOverflow'] || result['okOverflow'], 'the Related pane scrolls sideways on a phone'
    assert_empty result['failedErrors'] + result['okErrors']
  end

  def test_the_related_tab_ends_with_the_gaps_for_the_file_type_and_their_fixes
    result = run_scenario('relatedGaps')

    assert_equal 'May be missing from this tab', result['notes']['heading']
    assert_equal ['Calls · Called from Calls whose method name matches more than five definitions are left out. Fix: rubydex#959 ↗ · planned upstream',
                  'Calls · Uses Answers that land in a gem installed from git are left out. Fix: ours to fix'], result['notes']['items']
    assert_equal [['rubydex#959 ↗', 'https://github.com/Shopify/rubydex/pull/959', '_blank']], result['notes']['links']
    assert result['notes']['afterRows']
    assert_nil result['none']
    refute result['notesOverflow'], 'the gap block scrolls sideways on a phone'
    assert_empty result['notesErrors'] + result['noneErrors']
  end

  def test_the_related_tab_lists_files_by_kind_with_possible_rows_apart_and_a_row_opens_the_file_with_a_way_back
    result = run_scenario('related')

    assert_equal ['File', 'Related 2 +1'], result['tabs']
    assert result['nameInBody'], 'the file name is not in the panel body'
    assert_equal '1 possible, not verified', result['pillLabel']
    assert_equal %w[ftab-file], result['fileTab']
    assert_equal 'related', result['stored']
    assert_equal %w[ftab-related], result['relatedTab']
    assert_equal ['This PR · 2:true', 'All · 3:false'], result['scope']
    assert_equal '2 files only partly read', result['partial']
    assert_equal ['Uses · 1', 'Tested by · 1', 'Calls · possible only'], result['heads']
    assert_equal ['Possible · 1 · not verified'], result['sep']
    assert_equal %w[BUTTON BUTTON BUTTON], result['rows'].map { it['tag'] }
    assert_match(/\A×2 commit 2 log.rb:3 lib\/ a very long/, result['rows'][0]['text'])
    assert_match(/\AGemfile.lock:2 charge\z/, result['rows'].last['text'])
    assert result['rows'].all? { it['tall'] }, 'a related row is shorter than 44px'
    assert_equal 'dashed', result['maybeStyle']
    assert_equal 'guess', result['tagText']
    assert_nil result['detailBefore']
    assert_equal 'true', result['expanded']
    assert_equal 'Same method name, receiver type unknown, so this may be another class’s method.', result['detail']
    assert_nil result['detailAfter']
    assert_equal ['This PR · 2:false', 'All · 3:true'], result['allScope']
    assert_equal ['Routes to · 1', 'Uses · 1', 'Tested by · 1', 'Calls · possible only'], result['allHeads']
    assert_equal 3, result['chips']
    assert_equal %w[DIV BUTTON BUTTON BUTTON], result['allRows'].map { it['tag'] }
    assert_equal({ 'panel' => 'Gemfile.lock', 'tab' => %w[ftab-file], 'stored' => 'related', 'back' => '← Back to Related of app.rb', 'backBeforeName' => true,
                   'note' => 'Possible link, not verified: Same method name, receiver type unknown, so this may be another class’s method. From app.rb:3: charge' }, result['sameCommit'])
    assert_equal({ 'tab' => %w[ftab-related], 'panel' => 'app.rb', 'chip' => false }, result['backed'])
    refute result['noChipAfterBack']
    assert_equal %w[ftab-related], result['reloaded']
    assert_equal({ 'panel' => 'lib/log.rb', 'hash' => '#commit-2/file-1?tab=file&view=list&scope=this', 'tab' => %w[ftab-file], 'back' => '← Back to Related of app.rb', 'note' => nil }, result['otherCommit'])
    assert_equal({ 'panel' => 'app.rb', 'tab' => %w[ftab-related] }, result['otherBacked'])
    refute result['pickedByHand'], 'the back chip stays after a file is picked by hand'
    refute result['rewritten'], 'a rewritten commit page shows the tabs'
    assert_equal 'fp-h1', result['phoneBetween'][0]
    assert_equal 3, result['phoneRows'].size
    assert_operator result['phoneWidth'][0], :<=, result['phoneWidth'][1]
    phone = result['phoneRoute']
    assert_equal ['#commit-1/file-1?tab=related&view=list&scope=this&rel=lib/log.rb', 'Uses ×2 · tests log.rb', 'Relation 1 of 2', false, [false, false, false], '↕uses ×2 · tests'],
                 phone.values_at('hash', 'title', 'count', 'back', 'chrome', 'arrow')
    assert_equal [['app.rb:3', true], ['log.rb:3lib/', true]], phone['panes'].map { [it['head'], it['visible']] }
    assert_equal({ 'hash' => '#commit-1/file-1?tab=related&view=list&scope=this', 'tab' => %w[ftab-related], 'title' => 'app.rb' }, result['phoneBack'])
    assert_operator result['phoneWidthOpen'][0], :<=, result['phoneWidthOpen'][1]
    assert_empty result['errors']
  end

  def test_a_related_row_for_a_file_outside_the_pr_opens_the_whole_file_at_head_only_when_the_page_has_it
    result = run_scenario('relatedOutside')

    assert_equal %w[BUTTON DIV BUTTON BUTTON], result['rows'].map { it['tag'] }
    opened = result['opened']
    assert_equal ['#commit-1/outside-config%2Fmissing.rb:150?tab=file&view=list&scope=all', 'config/missing.rb', %w[150], 200], opened.values_at('hash', 'panel', 'shaded', 'lines')
    assert_equal ['Not in this PR · whole file at head', 'https://github.com/acme/shop/blob/c2/config/missing.rb', 'config/', '← Back to Related of app.rb', nil],
                 opened.values_at('tag', 'link', 'dir', 'back', 'note')
    assert_equal 'ln-out-config/missing.rb-150', opened['where']['focused']
    assert_operator opened['where']['top'], :>=, 0
    assert_operator opened['where']['top'], :<, opened['where']['height']
    assert_equal({ 'tab' => %w[ftab-related], 'panel' => 'app.rb', 'chip' => false }, result['backed'])
    assert_equal %w[rel-0000000000000001.txt], result['fetchedOnce']
    assert_equal 'Could not load this file. (404)', result['failed']['message']
    assert_match(/\APossible link, not verified:/, result['failed']['note'])
    assert_equal({ 'hash' => '#commit-1/file-1?tab=file', 'outside' => false }, result['pickedByHand'])
    assert_equal [['config/missing.rb', 'button'], ['lib/gone.rb', 'button'], ['lib/log.rb', 'button'], ['spec/x_spec.rb', nil]], result['graph']
    assert_equal({ 'rel' => 'config/missing.rb', 'right' => 'missing.rb:150 config/ Not in this PR · read only', 'picked' => ['config/missing.rb'] }, result['graphOpened'])
    opened = result['phoneOpened']
    assert_equal ['#commit-1/file-1?tab=related&view=list&scope=all&rel=config/missing.rb', 'Route missing.rb', 'Relation 2 of 3', false, [false, false, false]],
                 opened.values_at('hash', 'title', 'count', 'back', 'chrome')
    assert_equal [['app.rb:1', true], ['missing.rb:150config/Not in this PR · read only', true]], opened['panes'].map { [it['head'], it['visible']] }
    assert_operator opened['fits'][0], :<=, opened['fits'][1]
    assert_equal({ 'hash' => '#commit-1/outside-config%2Fmissing.rb:150', 'title' => 'config/missing.rb', 'back' => false, 'shaded' => %w[150] }, result['phoneLinked'].except('fits'))
    assert_operator result['phoneLinked']['fits'][0], :<=, result['phoneLinked']['fits'][1]
    assert_equal({ 'hash' => '#commit-1/outside-config%2Fmissing.rb:150', 'title' => 'config/missing.rb', 'shaded' => %w[150], 'back' => false }, result['phoneReloaded'].except('fits', 'where'))
    assert_operator result['phoneReloaded']['fits'][0], :<=, result['phoneReloaded']['fits'][1]
    assert_equal({ 'hash' => '#commit-1/file-1?tab=related&view=list&scope=all', 'tab' => %w[ftab-related], 'title' => 'app.rb' }, result['phoneBack'])
    assert_empty result['errors']
  end

  def test_gem_rows_sit_last_in_their_group_as_plain_possible_rows_and_open_the_locked_gem_file
    result = run_scenario('relatedGems')

    assert_equal 'Related 1', result['pill']
    assert_equal 1, result['thisPr'].size
    assert_equal ['This PR · 1', 'All · 1'], result['scope']
    assert_equal ['Uses · 1', 'Calls · possible only', 'Tests · possible only'], result['heads']
    assert_equal ['Possible · 1 · not verified'], result['sep']
    assert_equal [1, 3, 1], result['order'].map(&:size)
    assert_match(/gone\.rb/, result['order'][1][0])
    assert_match(/\Asidekiq-pro 7\.3\.0 .*pro\.rb:1/, result['order'][1][1])
    assert_match(/\Asolidus_core 4\.8\.1 ×2 .*core\.rb:7.* Spree\.config\z/, result['order'][1][2])
    assert_equal [%w[DIV SPAN], %w[BUTTON SPAN], %w[BUTTON SPAN]], result['rows'].last(3).map { it.values_at('row', 'tag') }
    assert_equal 'possible', result['rows'].last['tagText']
    assert_equal [false, false, false], result['rows'].last(3).map { it['detail'] }
    refute result['afterTagClick']
    assert_equal({ 'hash' => '#commit-1/outside-gem%3Asolidus_core-4.8.1%2Flib%2Fspree%2Fcore.rb:7?tab=file&view=list&scope=all', 'panel' => 'lib/spree/core.rb',
                   'note' => 'Gem code, not in this repo: solidus_core 4.8.1 as Gemfile.lock pins it. Read only.', 'link' => false, 'notInPr' => [],
                   'dir' => 'lib/ spree/', 'back' => '← Back to Related of app.rb', 'relNote' => false, 'lines' => 20 }, result['opened'])
    assert_equal({ 'tab' => %w[ftab-related], 'panel' => 'app.rb' }, result['backed'])
    assert_equal ['lib/gone.rb', 'lib/log.rb'], result['graph']
    assert_equal ['#commit-1/file-1?tab=related&view=list&scope=all&rel=gem:solidus_core-4.8.1/lib/spree/core.rb', 'Possible · calls ×2 core.rb', 'Relation 2 of 3', false],
                 result['phoneOpened'].values_at('hash', 'title', 'count', 'back')
    assert_equal [['app.rb:2', true], ['core.rb:7solidus_core 4.8.1 · lib/spree/Not in this PR · read only', true]], result['phoneOpened']['panes'].map { [it['head'], it['visible']] }
    assert_operator result['phoneOpened']['fits'][0], :<=, result['phoneOpened']['fits'][1]
    assert_empty result['errors']
  end

  def test_the_related_tab_draws_a_graph_of_the_files_around_this_one_and_a_node_opens_the_file_with_a_way_back
    result = run_scenario('relatedGraph')

    assert_equal({ 'view' => [], 'svg' => false, 'rows' => 3 }, result['listFirst'])
    graph = result['graph']
    assert_equal ['List:false', 'Graph:true'], graph['view']
    assert_nil graph['stored'], 'Open graph stored the viewer\'s own choice'
    refute graph['list'], 'the list is still drawn beside the graph'
    assert_equal 'Files related to app.rb', graph['label']
    assert_equal %w[lib/log.rb Gemfile.lock], graph['nodes'].map { it['path'] }
    assert graph['nodes'].all? { it['link'] && it['role'] == 'button' && it['dashed'].nil? }, 'an in-PR node is not a plain solid button'
    assert_equal ['log.rb, uses ×2 · tests', 'Gemfile.lock, possible · calls'], graph['nodes'].map { it['label'] }
    assert_equal [{ 'other' => 'lib/log.rb', 'dashed' => false, 'both' => true }, { 'other' => 'Gemfile.lock', 'dashed' => true, 'both' => false }], graph['edges']
    assert_equal %w[normal italic], graph['words'].map { it['italic'] }
    assert_empty graph['stray']
    assert_nil result['focusDashed']
    assert result['svgFits'], 'the graph is wider than its pane'
    all = result['all']
    assert_equal %w[false true], all['scope']
    assert_equal 5, all['nodes'].size
    assert_equal({ 'config/missing.rb' => '4 3', 'spec/app_spec.rb' => '4 3' }, all['nodes'].select { it['dashed'] && !it['link'] }.first(2).to_h { [it['path'], it['dashed']] })
    assert all['nodes'].reject { it['link'] }.all? { it['role'].nil? && it['dashed'] }, 'a file outside the PR is clickable or has a solid box'
    assert_equal [false, false, false, true, true], all['edges'].map { it['dashed'] }
    assert_empty all['stray']
    assert_equal({ 'view' => ['List:false', 'Graph:true'], 'svg' => true }, result['reloaded'])
    assert_equal({ 'hash' => '#commit-1/file-1/full', 'rel' => 'Gemfile.lock', 'heads' => ['app.rb:3', 'Gemfile.lock:2'], 'picked' => ['Gemfile.lock'] }, result['clicked'])
    assert_equal({ 'hash' => '#commit-1/file-1/full', 'rel' => 'lib/log.rb', 'heads' => ['app.rb:3', 'log.rb:3'], 'picked' => ['lib/log.rb'] }, result['entered'])
    assert_equal({ 'rel' => nil, 'view' => ['List:false', 'Graph:true'], 'svg' => true, 'relView' => false }, result['backToGraph'])
    assert_equal({ 'view' => ['List:true', 'Graph:false'], 'svg' => false }, result['backToList'])
    assert_equal 2, result['phoneThisPr']['nodes']
    assert_equal 5, result['phoneAll']['nodes']
    assert result['phoneAll']['cut'], 'a long file name is not cut'
    assert_empty result['phoneAll']['stray']
    assert_operator result['phoneThisPr']['fits'][0], :<=, result['phoneThisPr']['fits'][1]
    assert_operator result['phoneAll']['fits'][0], :<=, result['phoneAll']['fits'][1]
    assert_equal ['#commit-1/file-1?tab=related&view=graph&scope=all&rel=lib/log.rb', 'Uses ×2 · tests log.rb', 'Relation 1 of 2', false],
                 result['phoneOpened'].values_at('hash', 'title', 'count', 'back')
    assert_empty result['errors']
  end

  def test_the_relation_order_is_the_drawn_order_files_pointing_here_first_then_the_files_this_one_points_to
    result = run_scenario('relationOrder')

    assert_equal ['lib/log.rb', 'Gemfile.lock'], result['drawn']
    assert_equal 'lib/log.rb', result['first']
    assert_equal 'Relation 2 of 2', result['phoneCount']
    assert_empty result['errors']
  end

  def test_a_related_target_far_outside_the_patch_is_drawn_and_on_screen_after_the_click
    result = run_scenario('relatedFar')

    assert_equal 'ln-cc2-lib/log.rb-150', result['wide']['focused']
    assert_operator result['wide']['top'], :>=, 0
    assert_operator result['wide']['top'], :<, result['wide']['height']
    assert_equal [true, true], result['phone']['panes'].map { it['visible'] }
    assert_empty result['errors']
  end

  def test_the_commit_page_keeps_its_file_push_and_related_panel_in_the_address
    result = run_scenario('commitAddress')

    related = '#commit-1/file-3?tab=related&view=list&scope=all'
    { 'wide' => related, 'tablet' => related, 'narrow' => '#commit-1/file-3?tab=related&view=graph&scope=all' }.each do |width, address|
      run = result[width]
      assert_equal({ 'hash' => '#commit-1?tab=file', 'file' => 'app.rbmodified', 'panel' => %w[ftab-file] }, run['start'].slice('hash', 'file', 'panel'), width)
      assert_equal({ 'hash' => '#commit-1/file-3?tab=file', 'file' => 'log.rblib/added', 'panel' => %w[ftab-file] }, run['file'].slice('hash', 'file', 'panel'), width)
      assert_equal({ 'hash' => '#commit-1/file-3?tab=related&view=list&scope=this', 'panel' => %w[ftab-related] }, run['related'].slice('hash', 'panel'), width)
      assert_equal address, run['address'], width
      assert_equal %w[review-page:file-tab], run['all']['keys'], width
      assert_equal 1, [run['start'], run['file'], run['related'], run['all'], run['push'], run['graph']].compact.map { it['history'] }.uniq.size, "#{width}: a click added a history entry"
      assert_equal({ 'hash' => address, 'file' => 'log.rblib/added', 'seg' => ['Whole commit'], 'panel' => %w[ftab-related], 'keys' => [] }, run['cold'].except('history', 'pressed'), width)
      assert_equal "#{address}&push=2", run['push']['hash'], width
      assert_equal ['Push 2 · +1 −0'], run['push']['seg'], width
      assert_equal({ 'hash' => "#{address}&push=2", 'seg' => ['Push 2 · +1 −0'], 'file' => nil }, run['pushCold'].slice('hash', 'seg', 'file'), width)
      assert_equal({ 'hash' => address, 'seg' => ['Whole commit'], 'file' => 'log.rblib/added' }, run['whole'].slice('hash', 'seg', 'file'), width)
      assert_empty run['errors'], width
    end
    assert_equal [['This PR · 2'], ['All · 2']], %w[related all].map { result['wide'][it]['pressed'] }
    refute result['wide']['hasGraph']
    assert_equal ['List', 'This PR · 2'], result['narrow']['related']['pressed']
    assert_equal ['Graph', 'All · 2'], result['narrow']['cold']['pressed']
    assert_equal %w[app.rb], result['narrow']['nodes']
    assert result['narrow']['coldGraph'], 'a cold link with view=graph did not draw the graph'
    assert_equal %w[review-page:file-tab review-page:related-graph], result['narrow']['graph']['keys']
  end

  def test_on_a_phone_a_related_pick_opens_a_relation_page_with_everything_in_the_address
    result = run_scenario('phoneRelation')

    assert_equal '#commit-1/file-1?tab=file', result['entered']
    assert_equal({ 'hash' => '#commit-1/file-1?tab=related&view=graph&scope=this', 'tab' => %w[ftab-related], 'view' => ['List:false', 'Graph:true', 'This PR · 2:true', 'All · 2:false'] }, result['seeded'])
    assert_equal({ 'hash' => '#commit-1/file-1?tab=related&view=list&scope=this', 'tab' => %w[ftab-related] }, result['related'])
    assert_equal '#commit-1/file-1?tab=related&view=graph&scope=this', result['graph']['hash']
    assert_equal %w[related 1], result['graph']['stored']
    opened = result['opened']
    assert_equal ['#commit-1/file-1?tab=related&view=graph&scope=this&rel=lib/log.rb', 'Uses ×2 · tests log.rb', 'Relation 1 of 2', '↕uses ×2 · tests'], opened.values_at('hash', 'title', 'count', 'arrow')
    assert_equal [false, false, false], opened['chrome'], 'the relation page still draws the file header, the tabs or a diff head'
    refute opened['back']
    assert_equal [['app.rb:3', true], ['log.rb:3lib/', true]], opened['panes'].map { [it['head'], it['visible']] }
    assert_equal 1, opened['grew']
    assert_equal 'graph', opened['from']
    assert_equal [0, 'sticky'], opened['bar']
    assert_equal ['rvp-back:Back to Related:false', 'rvp-prev:Previous relation:true', 'rvp-next:Next relation:false'], opened['buttons']
    assert_operator opened['sideways'][0], :<=, opened['sideways'][1]
    down = result['down']
    assert_equal ['#commit-1/file-1?tab=related&view=graph&scope=this&rel=Gemfile.lock', 'Possible · calls Gemfile.lock', 'Relation 2 of 2', '↓possible · calls'], down.values_at('hash', 'title', 'count', 'arrow')
    assert_equal [true, true], [down['same'], down['changed']]
    assert_equal [true, true], down['panes'].map { it['visible'] }
    assert_equal ['rvp-back:false', 'rvp-prev:false', 'rvp-next:true'], down['buttons']
    assert_equal({ 'hash' => '#commit-1/file-1?tab=related&view=graph&scope=this&rel=lib/log.rb', 'same' => true }, result['up'])
    assert_equal({ 'hash' => '#commit-1/file-1?tab=related&view=graph&scope=this', 'view' => ['List:false', 'Graph:true', 'This PR · 2:true', 'All · 2:false'], 'svg' => true, 'tab' => %w[ftab-related] }, result['back'])
    fresh = result['fresh']
    assert_equal [opened['hash'], 'Relation 1 of 2'], fresh.values_at('hash', 'count')
    assert_equal [true, true], fresh['panes'].map { it['visible'] }
    assert_equal [[nil, nil], []], fresh.values_at('stored', 'keys')
    assert_equal({ 'hash' => '#commit-1/file-1?tab=related&view=graph&scope=this', 'same' => true, 'bar' => false, 'svg' => true }, result['freshBack'])
    assert_equal({ 'bar' => false, 'tab' => %w[ftab-related], 'tabs' => true }, result['stale'])
    assert_equal ['#commit-1/file-1?tab=related&view=list&scope=this&rel=lib/log.rb', 'Relation 1 of 2'], result['listRow'].values_at('hash', 'count')
    assert_empty result['errors']
  end

  def test_a_phone_lays_the_page_out_at_its_own_width_and_text_size_in_standards_mode
    result = run_scenario('phoneDevice')

    assert_equal({ 'mode' => 'CSS1Compat', 'width' => 390, 'drawer' => 'fixed', 'textSize' => '100%' }, result.slice('mode', 'width', 'drawer', 'textSize'))
    assert_empty result['errors']
  end

  def test_no_path_is_drawn_outside_the_path_view_and_no_page_overflows_sideways
    result = run_scenario('longPaths')

    assert_equal 14, result['views'].size
    assert_empty result['views'].transform_values { it['leaks'].map { |l| l['text'] } }.reject { |_, texts| texts.empty? }
    assert_empty result['views'].reject { |_, found| found['fits'] }.keys
    assert_empty result['errors']
  end

  def test_a_finding_to_check_reads_explanation_then_an_open_comment_then_the_verdict
    result = run_scenario('commentFirst')

    assert_equal %w[f-explanation f-bodycard f-proof f-call f-rows], result['order']
    assert result['open'], 'the comment box is not open'
    refute_equal 'f-body', result['focused']
    assert result['chipsInDetails'], 'the pills and found-at line are not in Edit details'
    assert result['impactInBox'], 'Impact is not editable in the explanation box'
    refute result['explainer']
    assert_equal 0, result['writesAfterLoad'], 'merely opening a finding wrote something'
    assert result['impactWrite'], 'editing Impact did not save'
    assert result['closed'], 'Cancel did not close the box'
    assert_empty result['errors']
  end

  def test_impact_and_steps_read_as_text_until_clicked_and_the_address_holds_which_one_is_being_edited
    result = run_scenario('readFirst')

    assert_equal({ 'hash' => '#finding-f1', 'box' => false, 'text' => 'charges twice', 'link' => nil }, result['read'])
    assert result['editButton'], 'Impact has no Edit button'
    assert_equal({ 'hash' => '#finding-f1?edit=impact', 'box' => true, 'text' => nil, 'link' => nil }, result['editing'])
    assert_equal 'f-impact', result['focused']
    assert result['fits'], 'the Impact box scrolls instead of growing with its text'
    assert result['impactWrite'], 'editing Impact did not save'
    assert_equal '#finding-f1', result['afterEscape']['hash']
    refute result['afterEscape']['box']
    assert_equal 'charged twice', result['afterEscape']['link']
    assert result['fromAddress']['box'], 'edit=impact in the address did not open the Impact box'
    assert_equal({ 'hash' => '#finding-f1', 'box' => false }, result['afterDone'].slice('hash', 'box'))
    assert_equal({ 'box' => false, 'text' => 'add two items' }, result['steps'])
    assert_equal '#finding-f1?panel=repro&edit=steps', result['stepsHash']
    assert_empty result['errors']
  end

  def test_the_files_view_folds_comments_to_a_strip_or_hides_them_behind_a_line_badge_for_the_session
    result = run_scenario('folds')

    strips = result['start']['strips']
    assert_equal [['fold-t-tq', 'true', 'Ask Claude', 'Is a still used?', 'Answered'],
                  ['fold-f-gh-9', 'true', '@ann', 'why b?', nil],
                  ['fold-f-f1', 'true', 'Finding', 'charges twice', 'blocking']], strips
    assert_equal 'Hide 3 comments', result['start']['all']
    assert result['start']['cardActs']

    assert_equal %w[fold-f-f1 false], result['folded']['strips'].last.first(2)
    refute result['folded']['cardActs'], 'a folded finding still draws its card'
    assert_equal({ 'f-f1' => { 'n' => 0 } }, result['folded']['stored'])
    assert_equal %w[fold-f-f1 false], result['reloaded']['strips'].last.first(2), 'the fold did not survive a reload'

    assert_empty result['hidden']['strips']
    assert_equal 'Show 3 comments', result['hidden']['all']
    assert_equal [['1', 'Show 1 hidden comment on this line'], ['2', 'Show 1 hidden comment on this line'], ['3', 'Show 1 hidden comment on this line']], result['hidden']['guts']

    assert_equal [%w[fold-f-gh-9 true]], result['oneLine']['strips'].map { it.first(2) }
    assert_equal %w[1 3], result['oneLine']['guts'].map(&:first)

    assert_equal %w[true true true], result['shown']['strips'].map { it[1] }
    assert_equal 'Hide 3 comments', result['shown']['all']
    assert_empty result['shown']['stored']

    assert_equal({ 'strips' => 0, 'all' => false, 'cards' => 3 }, result['commitPage'])

    replied = result['replied']['strips'].to_h { [it[0], it[1]] }
    assert_equal({ 'fold-t-tq' => 'true', 'fold-f-gh-9' => 'true', 'fold-f-f1' => 'false' }, replied, 'a new reply does not reopen its card')
    assert_equal({ 'f-f1' => { 'n' => 0 } }, result['replied']['stored'])
    assert_empty result['errors']
  end

  def test_the_files_view_opens_a_file_across_the_page_changes_file_from_its_sidebar_and_esc_returns_to_the_commit_as_it_was
    result = run_scenario('filesView')

    assert_equal '#commit-1', result['hashBefore']
    assert_operator result['scrollBefore'], :>, 0
    assert result['sideBefore'] && result['mainBefore'], 'the commit page is not showing its list and body'
    assert_match %r{\A#commit-1/file-\d+/full\?layout=split\z}, result['fullHash']
    assert_includes result['fullClass'].split, 'fx'
    refute result['sideInFull'], 'the left column is still showing in the Files view'
    refute result['mainInFull'], 'the page body is still showing in the Files view'
    assert_operator result['topAfter'], :>, result['topBefore'], 'Next change did not scroll the diff'
    assert_operator result['fileRows'], :>=, 2
    assert_match %r{\A#commit-1/file-\d+/full\?layout=split\z}, result['otherHash']
    refute_equal result['fullHash'], result['otherHash']
    assert_includes result['otherClass'].split, 'fx'
    assert_equal '#commit-1', result['hashAfter']
    refute_includes result['classAfter'].split, 'fx'
    assert result['sideAfter'] && result['mainAfter'], 'Esc did not bring back the commit page'
    assert_equal result['scrollBefore'], result['scrollAfter']
    assert_empty result['errors']
  end

  def test_picking_a_related_file_in_the_files_view_shows_the_relation_in_the_address_and_history_and_esc_brings_the_diff_back_as_it_was
    result = run_scenario('relationView')

    assert_equal '#commit-1/file-1/full?side=files&layout=split', result['entered']
    assert_equal({ 'side' => 'related', 'view' => 'list', 'scope' => 'this', 'layout' => 'split' }, result['related'])
    assert_equal 'related', result['storedTab']
    pick = result['pick']
    assert_equal({ 'side' => 'related', 'view' => 'list', 'scope' => 'this', 'rel' => 'lib/log.rb', 'layout' => 'split' }, pick['params'])
    left, right = pick['panes']
    assert_equal ['app.rb:3', 'log.rb:60'], [left['head'], right['head']]
    assert_equal 'lib/', right['dir']
    assert right['focusVisible'] && left['focusVisible'], 'a pane did not show its focused line'
    assert_equal 'log 60', right['focusText']
    assert right['focusFrac'].between?(20, 45), "focus line at #{right['focusFrac']}% of the pane"
    assert_equal %w[20px 12px], [right['lineHeight'], right['fontSize']]
    assert_equal 'auto', right['overflowY']
    assert_operator left['cards'], :>, 0
    assert_equal [0, 0], [left['acts'], right['acts']]
    assert_equal [0, 0], [left['buttons'], right['buttons']]
    assert_equal '↔ uses ×2 · tests', pick['mid']
    assert_equal %w[true true], [pick['current'].first.first, pick['current'].last.first]
    assert_equal 1, pick['lengthDelta']
    assert pick['diffGone'] && pick['sideStill'], 'the relation did not replace the diff beside the Related list'
    assert_equal 'Gemfile.lock', result['second']['params']['rel']
    assert_equal ['app.rb:1', 'Gemfile.lock:2'], result['second']['panes'].map { it['head'] }
    assert_equal 1, result['second']['lengthDelta'], 'a second pick added a history entry'
    assert_equal({ 'hash' => '#commit-1/file-1/full?side=related&view=list&scope=this&layout=split', 'scroll' => result['scrollBefore'], 'relView' => false }, result['back'])
    assert_equal '#commit-1?tab=file', result['left']
    assert_equal '#commit-1/file-1/full?side=related&view=list&scope=this&layout=split', result['reenter']
    assert_equal({ 'side' => 'related', 'view' => 'graph', 'scope' => 'this', 'rel' => 'lib/log.rb', 'layout' => 'split' }, result['graph']['params'])
    assert_equal ['lib/log.rb'], result['graph']['picked']
    assert_equal ['1', '2.5px'], [result['graph']['stored'], result['graph']['stroke']]
    assert_equal 'list', result['list']['params']['view']
    assert result['list']['relView'], 'switching to List dropped the relation'
    assert_equal ['app.rb:3', 'log.rb:60'], result['fresh']['pairs']
    assert_equal [nil, nil], result['fresh']['storage'], 'opening an address wrote the viewer\'s own choices'
    refute result['stale']['relView'], 'a rel that matches no file showed a relation'
    assert_equal '#commit-1/file-1/full?side=files&layout=split', result['link']['hash']
    assert_equal 'ln-cc1-app.rb-3', result['link']['focused']
    assert_empty result['errors']
  end

  def test_open_graph_sits_on_the_docked_and_tablet_commit_pages_in_place_of_the_graph_switch_and_lands_in_the_files_view_on_the_first_box
    result = run_scenario('openGraph')

    href = '#commit-1/file-1/full?side=related&view=graph&scope=this&rel=lib/log.rb'
    assert_equal({ 'tag' => 'A', 'href' => href, 'name' => 'Open graph', 'cls' => 'btn small' }, result['fileTab'])
    assert_equal({ 'link' => result['fileTab'], 'switches' => 0, 'rows' => 1, 'svg' => false }, result['relatedTab'])
    assert_equal({ 'switches' => 0, 'svg' => false, 'rows' => 1 }, result['storedGraph'], 'a stored Graph choice drew the graph on the docked commit page')
    landed = result['landed']
    assert_equal "#{href}&layout=split", landed['hash']
    assert_equal [true, ['lib/log.rb'], ['List:false', 'Graph:true']], landed.values_at('fx', 'picked', 'view')
    assert_equal ['app.rb:3', 'log.rb:3'], landed['heads']
    assert_equal [nil, nil], landed['stored'], 'Open graph stored a choice'
    assert_equal '#commit-1?tab=related&view=list&scope=this', result['graphLeft'], 'Esc on the opened relation did not leave the Files view in one step'
    assert_equal({ 'button' => false, 'tabs' => true }, result['noRelated'])
    assert_equal({ 'button' => true, 'switches' => 0 }, result['tablet'], 'the 900 px commit page kept the Graph switch')
    assert_equal({ 'button' => false, 'switches' => 1 }, result['inline'])
    assert result['inlineGraph'], 'the inline Graph switch no longer draws the graph'
    assert_empty result['errors']
  end

  def test_a_tablet_gets_the_files_view_with_its_sidebar_in_a_drawer_that_the_address_remembers_and_picks_shut
    result = run_scenario('tablet')

    entered = result['entered']
    assert_includes entered['cls'].split, 'fx'
    assert_includes entered['cls'].split, 'fxd'
    refute entered['shown'], 'the drawer was open on entering'
    assert_in_delta entered['viewport'], entered['main'], 4
    assert_equal({ 'text' => 'Files · Related', 'expanded' => 'false', 'controls' => 'fx-side' }, entered['button'])
    refute entered['related'], 'the shut drawer drew its Related pane'
    opened = result['opened']
    assert_includes opened['hash'], 'drawer=open'
    assert opened['shown'] && opened['above'], 'the button did not open the drawer over the diff'
    assert_equal ['true', 0, 360], opened.values_at('expanded', 'delta', 'width')
    assert opened['focus'] == 'fx-side' || opened['focus'].start_with?('fxtab'), "focus after opening was #{opened['focus']}"
    assert result['fresh']['shown'] && result['fresh']['scrim'], 'an address with drawer=open did not open it in a fresh browser'
    assert_equal({ 'shown' => false, 'focus' => 'fx-toggle', 'expanded' => 'false' }, result['scrim'].slice('shown', 'focus', 'expanded'))
    refute_includes result['scrim']['hash'], 'drawer'
    assert_includes result['filePick']['hash'], 'file-2'
    refute_includes result['filePick']['hash'], 'drawer'
    refute result['filePick']['shown'], 'a file pick left the drawer open'
    assert_equal 'fx-main', result['filePick']['focus']
    pick = result['boxPick']
    assert pick['relView'] && !pick['shown'], 'a box pick did not show the relation and shut the drawer'
    refute_includes pick['hash'], 'drawer'
    assert_equal 1, pick['delta']
    assert_equal({ 'hash' => '#commit-1/file-1/full?side=related&view=list&scope=this&layout=split', 'shown' => false, 'fxd' => true }, result['back'])
    refute_includes result['escLeft']['hash'], 'drawer'
    refute result['escLeft']['fx']
    refute_includes result['escBack']['hash'], 'drawer'
    refute result['escBack']['shown'], 'Back after Esc reopened the drawer'
    refute_includes result['closed']['hash'], 'drawer'
    refute result['closed']['shown']
    assert_includes result['graph']['hash'], 'drawer=open'
    assert_includes result['graph']['hash'], 'view=graph'
    assert result['graph']['shown'], 'the Graph switch shut the drawer'
    find = result['findEsc']
    assert_equal [false, true, 'fx-toggle'], [find['shown'], find['fx'], find['focus']]
    refute_includes find['hash'], 'drawer'
    assert_equal '#commit-1?tab=file', result['secondEsc']['hash']
    refute result['secondEsc']['fx']
    commit = result['commit']
    assert_equal [0, '#commit-1/file-1/full', '#commit-1/file-1/full?side=related&view=graph&scope=this&rel=lib/log.rb'], [commit['switches'], commit['pfull'], commit['graph']]
    assert_equal '#commit-1/file-1/full?side=files&layout=split', result['fKey']['hash'], 'f did not enter the Files view on the tablet commit page'
    bar = result['bar']
    assert_includes bar['title'], 'log.rb'
    assert_equal ['Relation 1 of 2', 'lib/log.rb', 'static', [0, 0]], bar.values_at('count', 'rel', 'position', 'barBox')
    assert_equal [['rvp-close', 'Close the relation', false], ['rvp-prev', 'Previous relation', true], ['rvp-next', 'Next relation', false]], bar['buttons']
    assert_equal 1, bar['panes'].uniq.size, 'the panes are not the same width'
    assert_operator bar['view'], :>, bar['host'] - 120, 'the relation view did not fill the height under the bar'
    nxt = result['next']
    assert_equal ['Uses e0.rb', 'Relation 2 of 2', 'extra/e0.rb', 0], nxt.values_at('title', 'count', 'rel', 'delta')
    assert_equal({ 'hash' => '#commit-1/file-1/full?side=related&view=graph&scope=this&layout=split', 'rel' => false, 'bar' => false, 'shown' => false }, result['barClosed'])
    refute result['deskBar'], 'the desktop relation view drew the bar'
    assert_equal({ 'switches' => 1, 'graph' => false, 'pfull' => false }, result['small'])
    assert_equal({ 'fx' => false, 'fxd' => false }, result['narrow'])
    resized = result['resized']
    assert_equal [true, true, false, false, 2], resized.values_at('fx', 'shown', 'scrim', 'toggle', 'tabs')
    assert_in_delta 360, resized['side'], 2
    assert_empty result['errors']
  end

  def test_an_outside_file_opens_in_the_files_view_from_the_relation_view_and_by_address_and_is_read_only
    result = run_scenario('outsideFull')

    assert_equal '#commit-1/outside-config%2Fmissing.rb:20/full?side=files', result['address']
    [result['opened'], result['direct']].each do |v|
      assert v['fx'], 'the Files view did not open'
      assert_equal '20', v['focusLine']
      assert v['focusVisible'], 'the focused line is not on screen'
      assert_equal [['Changes', false, true], ['Whole file', true, false]], v['view']
      assert_equal [true, true], v['layout']
      assert_equal [true, false], v['layoutPressed'], 'the disabled layout switch does not show Unified pressed'
      assert_equal 0, v['buttons'], 'line numbers are buttons'
      assert_equal 'missing.rb config/ Not in this PR · read only', v['header']
      assert_equal 0, v['current']
      refute v['hasRel']
      assert_equal 40, v['rows']
    end
    assert_equal ['Files · 2'], result['opened']['tabs']
    assert_equal '#commit-1/file-1/full?side=related&view=list&scope=all&rel=config/missing.rb&layout=split', result['backToRel']
    assert_equal({ 'hash' => '#commit-1?tab=file', 'fx' => false }, result['left'])
    big = result['big']
    assert_equal '2500', big['focusLine']
    assert big['focusVisible']
    assert_operator big['blocks'], :>, 1, 'a 3,000 line outside file was not drawn in blocks'
    assert_equal 3000, big['rows']
    assert_equal 'Not in this PR · read only', result['gem']['header'].sub(%r{\A.*rails 7\.1\.0 }, '')
    assert_match(/rails 7\.1\.0/, result['gem']['header'])
    assert_equal '#commit-1?tab=file', result['gemLeft']
    assert_equal '#commit-1?tab=file', result['backArrow']
    assert_empty result['errors']
  end

  def test_the_files_view_draws_a_changed_file_split_side_by_side_by_default_and_the_switch_and_the_width_fall_back_to_unified
    result = run_scenario('split')

    assert result['start']['split'] && result['start']['switch'], 'the Files view did not open side by side with the switch'
    assert_equal 'true', result['start']['pressed']
    assert_equal [['    total = amount', '    total = amount * 2'], ['    log("charged")', '    log("charged #{total}")']], result['pair'].map { [it['left'], it['right']] }
    assert(result['pair'].all? { it['chg'] })
    assert_equal %w[row row note chg note chg row row row], result['rows'].map { it.strip.empty? ? 'row' : it }
    assert(result['card'].all? { it['card'] }, 'a note row does not hold its card')
    assert_equal '    total = amount * 2', result['card'].last['prev']
    assert_equal({ '3' => 'lo-cc1-app.rb-3', '4' => 'lo-cc1-app.rb-4' }, result['leftCells'].to_h { [it['text'], it['button']] }.compact)
    assert_equal 'LEFT', result['comment']['data']['side']
    assert_equal 3, result['comment']['data']['line']
    assert_equal '    total = amount', result['comment']['data']['line_text']
    assert_operator result['topAfter'], :>, result['topBefore'], 'Next change did not scroll the diff'
    assert result['changeStep']['chg'], "Next change stopped on #{result['changeStep']['text'].inspect}"
    assert_equal 'l', result['pickLeft']['pick']
    assert_equal 'none', result['pickLeft']['otherSelect']
    refute_equal 'none', result['pickLeft']['ownSelect']
    assert_equal 'r', result['pickRight']['pick']
    assert_equal 'none', result['pickRight']['otherSelect']
    refute_equal 'none', result['pickRight']['ownSelect']
    refute result['unified']['state']['split']
    assert_equal 'unified', result['unified']['stored']
    assert_equal 'true', result['unified']['pressed']
    refute result['reloaded']['state']['split'], 'the unified choice did not survive a reload'
    assert_equal 'unified', result['reloaded']['stored']
    assert result['restored']['state']['split']
    assert_equal 'split', result['restored']['stored']
    refute result['narrow']['state']['split'], 'a narrow diff area still drew side by side'
    refute result['narrow']['state']['switch'], 'a narrow diff area still showed the switch'
    assert_equal 'split', result['narrow']['stored']
    assert result['wide']['state']['split'] && result['wide']['state']['switch'], 'widening did not bring side by side back'
    assert_empty result['errors']
  end

  def test_reproductions_on_the_page_show_their_verdict_command_files_runs_screenshots_and_only_https_links
    result = run_scenario('reproductions')
    app, spec, unit = result['cards']

    assert_equal ['Reproduced Walked the checkout on the review app', 'Not attempted Request spec', 'Reproduced Unit test'], [app, spec, unit].map { it['summary'] }
    assert_equal [['review app', 'https://shop.example.com/cart', 'fail', 'charged twice']], app['rows']
    assert_equal ['https://shop.example.com/cart', 'https://shop.example.com/orders/1'], app['links']
    assert_equal 2, app['shots']
    assert_includes spec['text'], 'no test database'
    assert_equal ['make test', 'assert(total == 1);', 'expected 1, got 2'], unit['pres']
    assert_equal [['head', 'abcdef1234', 'expected pass', 'fail', 'Hide log', 'expected 1, got 2'], %w[base 1234567abc expected\ pass pass]], unit['rows']
    assert_empty result['errors']
  end

  def test_a_long_file_in_the_files_view_is_drawn_in_aligned_blocks_that_never_cut_a_change_run_and_the_docked_panel_stays_one_table
    result = run_scenario('blocks')

    assert_equal({ 'blocks' => 0, 'tables' => 1 }, result['docked'])
    %w[split unified].each do |layout|
      measure = result[layout]['measure']
      assert measure['overflowing'], "#{layout}: the fixture does not scroll sideways"
      refute measure['shownClipped'], "#{layout}: a block is narrower than its table"
      assert_operator measure['count'], :>=, 4, "#{layout}: too few blocks"
      assert(measure['tables'].all?(1), "#{layout}: a block holds more than one table")
      assert_equal 1, measure['widths'].uniq.size, "#{layout}: block tables differ in width #{measure['widths'].uniq}"
      assert_operator measure['scrollWidth'], :>=, measure['widths'].first, "#{layout}: the scroller does not reach the end of the tables"
      assert_equal 1, measure['lnWidths'].uniq.size, "#{layout}: line number column differs between first and last block"
      assert_equal 0, measure['splitRuns'], "#{layout}: a change run is cut between two blocks"
      assert(measure['codeRows'][0...-1].all? { it >= 50 }, "#{layout}: a block closed before 50 code rows")
      assert(measure['gaps'].all?(0), "#{layout}: blocks are separated by #{measure['gaps']}")
      walk = result[layout]['walk']
      assert_equal 4, walk['starts'].size, "#{layout}: expected four change runs"
      assert_equal walk['starts'], walk['seen'].first(4), "#{layout}: change down did not visit each run in order"
      assert_equal(layout == 'split' ? '300' : '280', result[layout]['select']['line'])
      assert result[layout]['select']['sameBlock'], "#{layout}: the selection bar left its block"
    end
    assert_empty result['errors']
  end

  def test_side_by_side_without_wrapping_sizes_each_half_to_the_typical_line_and_wraps_only_the_lines_wider_than_that
    result = run_scenario('longlines')
    ctx_line, add_line = result['texts'].values_at('ctx', 'add')

    start = result['start']
    max_block = 2 * (120 * start['ch'] + 54 + 18 + 16) + 2
    assert start['rightLn'] && start['rightLn'] < start['scrollerRight'], "the right half is off screen: #{start['rightLn']} vs #{start['scrollerRight']}"
    assert_operator start['blockWidth'], :<=, max_block, 'the block is wider than two halves of 120 columns'
    [start, result['late']].each do |m|
      assert_operator m['blockWidth'], :<=, max_block
      assert_equal 1, m['splitWidths'].size
    end

    { 'start' => ctx_line, 'late' => add_line }.each do |at, line|
      cell = result[at]['longCells'].find { it['text'] == line }
      assert cell, "#{at}: the long line is not whole in the DOM"
      assert cell['lw'], "#{at}: the long cell lacks the lw class"
      assert_operator cell['h'], :>, 24
      assert_includes result[at]['lw'], line
      assert(result[at]['lw'].all? { [ctx_line, add_line].include?(it) }, "#{at}: a cell that is not a long line has the lw class")
      assert_operator result[at]['tallCount'], :<=, 2, "#{at}: more than the long rows are taller than 24 px"
      assert result[at]['tallAreLong']
      assert result[at]['others24'], "#{at}: another row is not 24 px"
    end

    wrap_on = result['wrapOn']
    assert_equal wrap_on['scrollerWidth'], wrap_on['blockWidth'].round, 'with wrap on the block no longer fits the view'
    refute wrap_on['overflowing'], 'with wrap on the diff still scrolls sideways'
    assert_includes wrap_on['longCells'].map { it['text'] }, ctx_line
    assert(wrap_on['longCells'].all? { it['h'] > 24 })

    unified = result['unified']
    assert_equal 0, unified['unifiedLw']
    assert_equal 0, unified['lw'].size
    assert unified['overflowing'], 'unified without wrapping no longer scrolls sideways'
    assert_operator unified['blockWidth'], :>, unified['scrollerWidth']
    assert_empty result['errors']
  end

  def test_the_files_view_draws_what_is_near_first_keeps_built_blocks_across_renders_and_fills_the_rest_in_idle_time
    result = run_scenario('progressive')

    assert_equal({ 'blocks' => 0, 'rph' => 0, 'tables' => 1 }, result['docked'])
    assert_operator result['enter']['rph'], :>, 0, 'nothing was left to fill after entering'
    assert_operator result['enter']['firstGap'], :>=, 0, 'a placeholder sits inside the first screens'
    assert_operator result['enter']['fillMs'], :<, 8000
    assert_operator result['enterUnified']['rph'], :>, 0
    %w[split unified].each do |layout|
      assert_equal 0, result[layout]['lines']['count'], "#{layout}: lines missing after the fill #{result[layout]['lines']['missing']}"
      %w[off on].each do |wrap|
        pick = result[layout][wrap]
        assert_operator pick['drift'], :<=, 2, "#{layout}, wrap #{wrap}: the click moved the scroller by #{pick['drift']}"
        assert_equal '2500', pick['barAfter'], "#{layout}, wrap #{wrap}: the selection bar is not under line 2500"
        assert_equal pick['total'], pick['same']['count'], "#{layout}, wrap #{wrap}: the block count changed"
        assert_equal 0, pick['same']['strangers'], "#{layout}, wrap #{wrap}: a block other than the clicked one or one holding a card was rebuilt"
        assert pick['same']['holdsFresh'], "#{layout}, wrap #{wrap}: the clicked block was not rebuilt"
        assert_equal 0, pick['same']['rph'], "#{layout}, wrap #{wrap}: placeholders came back"
      end
    end
    assert_equal 'value_1000 = CHANGED|value_1000 = CHANGED', result['stale']['text']
    fold = result['fold']
    refute fold['before'], 'the folded lines were drawn before the fold opened'
    assert fold['focused'], 'the opened fold did not focus its first line'
    assert_equal 0, fold['shown']['missing']
    opened = fold['from'] + 2 - 6
    assert_equal "value_#{opened} = compute(#{opened})|value_#{opened} = compute(#{opened})", fold['shown']['text']
    refute fold['shown']['still']
    assert_equal 'ln-rv-r-cc1-app.rb-2900', result['linked']['focused']
    assert result['linked']['onScreen'], 'the linked line is not on screen in its pane'
    assert_operator result['linked']['rph'], :>, 0
    assert result['anchored']['line'], 'no line was drawn while filling'
    assert_operator result['anchored']['worst'], :<=, 2, 'the scroller lost its place while blocks above it were drawn'
    stepped = result['stepped']
    assert_equal [100, 700, 1300, 1900, 2500, 2900].map { "old_#{it}_0 = 0|new_#{it}_0 = 0" }, stepped['heads'].first(6)
    assert(stepped['tops'].first(6).each_cons(2).all? { |a, b| b > a }, "change down did not move forward each press #{stepped['tops']}")
    assert_operator stepped['rphs'].first, :>, 0
    assert_empty result['errors']
  end

  def test_the_files_view_builds_the_commits_other_files_in_idle_time_without_evicting_the_open_one
    result = run_scenario('predraw')

    %w[split unified].each do |layout|
      pre = result[layout]
      assert pre['now']['onFile2'], "#{layout}: the switch did not reach the second file"
      assert_equal 0, pre['now']['rph'], "#{layout}: the second file still had placeholders right after the switch"
      assert_operator pre['now']['blocks'], :>, 1, "#{layout}: the second file drew no blocks"
      assert_operator pre['cold']['rph'], :>, 0, "#{layout}: without pre-drawing the switch left no placeholders, so the check above proves nothing"
      assert_equal 0, pre['now']['hl'], "#{layout}: the second file was coloured before the highlighter had its tokens"
      assert_operator pre['later']['visible'], :>, 0, "#{layout}: no code on the first screen after the switch"
      assert_equal pre['later']['visible'], pre['later']['coloured'], "#{layout}: code on the first screen was not coloured"
    end
    cap = result['capped']
    assert_equal cap['first'], cap['kept']['kept'], 'pre-drawing evicted blocks of the open file'
    assert_equal 0, cap['kept']['rph']
    assert_operator cap['drawn']['rph'], :>, 0, 'the second file was cached whole, so the cap was never reached'
    assert_operator cap['drawn']['blocks'] - cap['drawn']['rph'], :>, 250, 'pre-drawing stopped long before the cap'
    assert_empty result['errors']
  end

  def test_code_is_coloured_in_light_and_dark_from_the_shared_highlighter_or_the_page_copy_and_stays_plain_without_either
    result = run_scenario('colours')

    ['+', '-', ''].each do |kind|
      row = result['light'].find { it['kind'] == kind && it['coloured'] && it['spans'] > 1 }
      refute_nil row, "no coloured #{kind.inspect} row in the light scheme"
      index = row['colours'].index { it != row['base'] }
      refute_nil index, "no span of the #{kind.inspect} row differs from the cell colour"
      dark = result['dark'].find { it['text'] == row['text'] && it['kind'] == kind }
      refute_equal row['colours'][index], dark['colours'][index], "the #{kind.inspect} row has the same span colour in the dark scheme"
    end
    first = result['light'].first
    assert_equal first['text'], result['comment']['data']['line_text']
    assert_equal 1, result['comment']['data']['line']
    assert_empty result['lightErrors'] + result['darkErrors']
    assert_equal 1, result['lightLoaded'].size, result['lightLoaded'].inspect
    assert_match %r{\A/a/shiki-\h{16}\.js\z}, result['lightLoaded'].first
    assert_equal ['/a/', '/r/acme/shop/7/'], result['fallbackLoaded'].map { it[%r{\A/(a|r/acme/shop/7)/}] }
    assert_equal result['light'].map { [it['text'], it['coloured']] }, result['fallback'].map { [it['text'], it['coloured']] }
    assert_empty result['fallbackErrors']
    assert_equal ['/a/', '/r/acme/shop/7/'], result['plainLoaded'].map { it[%r{\A/(a|r/acme/shop/7)/}] }
    assert_equal result['light'].map { it['text'] }, result['plain'].map { it['text'] }
    assert result['plain'].none? { it['coloured'] || it['spans'].positive? }, 'rows were coloured without the highlighter'
    assert_empty result['plainErrors']
  end

  def test_a_stale_page_lists_comments_from_others_and_flags_unposted_work
    result = run_scenario('toCheck')

    assert_equal %w[gh-10 gh-11 gh-12 gh-9], result['toCheck'].sort
    assert_equal ['gh-12'], result['draftLines']
    assert_equal %w[gh-10 gh-11], result['rebuildLines'].sort
    refute result['outdatedWord'], 'a missing-commit item is called outdated'
    first, second = result['rows']
    assert_includes first['text'], '1 to check'
    refute_includes first['badge'], 'done'
    assert_includes second['text'], '1 to check'
    assert_includes second['text'], '1 draft not posted'
    assert result['group'], 'no Not on a commit group'
    assert_equal %w[#finding-gh-10 #finding-gh-11], result['rebuildItems'].sort
    assert result['wideFits'] && result['phoneFits'] && result['phoneSideFits'], 'the page overflows sideways'
    assert_empty result['errors']
  end

  def test_an_external_thread_resolved_on_github_is_hidden_until_someone_replies
    result = run_scenario('resolvedOnGitHub')

    commit, other = result.values_at('commit', 'other')
    refute_includes commit['side'], '#finding-gh-20'
    refute_includes commit['overview'], '#finding-gh-20'
    refute_includes commit['sideText'], 'gh-20 subject'
    assert_includes commit['side'], '#finding-gh-21'
    assert_includes commit['overview'], '#finding-gh-22'
    assert_equal({ '#finding-gh-21' => 'New reply', '#finding-gh-22' => nil }, commit['ends'])
    assert_equal ['#finding-gh-21'], commit['amberEnds']
    refute_includes other['panel'], 'gh-20 subject'
    assert_includes other['panel'], 'gh-21 subject'
    refute_includes result['toCheck'], 'gh-20'
    assert_includes result['toCheck'], 'gh-21'
    assert_includes result['direct'], 'gh-20 subject'
    assert_empty result['errors']
  end

  def test_a_long_walk_transcript_scrolls_inside_its_box_on_a_phone
    result = run_scenario('transcriptOnPhone')

    assert_includes result['log'], 'HTTP/1.1 400 Bad Request'
    assert result['fits'], 'the transcript widens the page past the screen'
    assert_empty result['errors']
  end
end

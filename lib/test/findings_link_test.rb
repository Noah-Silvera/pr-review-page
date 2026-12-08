require_relative 'code_links_fixture'
require_relative 'code_links_gem_fixture'
require_relative 'gem_archive_fixture'
require_relative 'fake_site'
require_relative '../findings_link'

class FindingsLinkTest < Minitest::Test
  Refused = GenerateReviewArtifact::Commands::Refused
  FindingsLink = GenerateReviewArtifact::FindingsLink

  def setup
    @tmp = Dir.mktmpdir
    @state_home = ENV.fetch('XDG_STATE_HOME', nil)
    ENV['XDG_STATE_HOME'] = File.join(@tmp, 'state')
    @cache_home = ENV.fetch('XDG_CACHE_HOME', nil)
    ENV['XDG_CACHE_HOME'] = File.join(@tmp, 'cache')
  end

  def teardown
    @state_home ? ENV['XDG_STATE_HOME'] = @state_home : ENV.delete('XDG_STATE_HOME')
    @cache_home ? ENV['XDG_CACHE_HOME'] = @cache_home : ENV.delete('XDG_CACHE_HOME')
    FileUtils.rm_rf(@tmp)
  end

  def repo = CodeLinksFixture.repo

  def finding(id, **extra)
    { 'id' => id, 'commit' => repo.head, 'label' => 'issue', 'tag' => 'non-blocking', 'confidence' => 'plausible', 'file' => 'lib/tasks/validate.rake', 'line' => 3,
      'subject' => "see lib/tasks/validate.rake #{id}", 'explanation' => "explanation #{id}", 'impact' => "impact #{id}", 'behavior_claim' => false }.merge(extra.transform_keys(&:to_s))
  end

  def doc(findings) = { 'pr' => { 'repo' => 'acme/shop', 'number' => 7 }, 'commits' => [{ 'sha' => repo.head }], 'findings' => findings, 'dropped' => [] }

  def in_file = File.join(@tmp, 'in.json')

  def out_file = File.join(@tmp, 'out.json')

  def report_file = File.join(@tmp, 'report.json')

  def link(findings, *extra, github_for: github)
    File.write(in_file, JSON.generate(doc(findings)))
    printed = capture_io { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', repo.head, '--base', repo.base, '--main', repo.main, *extra], github_for:) }.first
    [JSON.parse(File.read(out_file)), printed]
  end

  def main_blob(path, anchor = '') = "https://github.com/acme/shop/blob/#{repo.main}/#{path}#{anchor}"

  def test_explanation_suggestion_and_reproduction_steps_are_rewritten
    result, printed = link([finding('f1', explanation: 'lib/tasks/validate.rake:2 breaks', suggestion: 'use `FooBar` instead', reproduction_steps: '1. open spree/admin/x/_form.html.erb:64')])
    rewritten = result['findings'].first

    assert_equal "[lib/tasks/validate.rake:2](#{main_blob('lib/tasks/validate.rake', '#L2')}) breaks", rewritten['explanation']
    assert_equal "use [`FooBar`](#{main_blob('app/models/foo_bar.rb', '#L3')}) instead", rewritten['suggestion']
    assert_equal "1. open [spree/admin/x/_form.html.erb:64](#{main_blob('app/views/spree/admin/x/_form.html.erb', '#L64')})", rewritten['reproduction_steps']
    assert_equal "3 links in 1 findings written to #{out_file} (0 left unlinked)\n", printed
  end

  def test_a_short_reference_links_to_the_findings_own_file
    result, printed = link([finding('f1', explanation: 'the guard fails at :2 and line 3', file: 'lib/tasks/validate.rake')])

    assert_equal "the guard fails at [:2](#{main_blob('lib/tasks/validate.rake', '#L2')}) and [line 3](#{main_blob('lib/tasks/validate.rake', '#L3')})", result['findings'].first['explanation']
    assert_equal "2 links in 1 findings written to #{out_file} (0 left unlinked)\n", printed
  end

  def test_each_finding_is_linked_at_its_own_commit
    result, = link([finding('f1', commit: repo.first, explanation: 'app/models/shifted.rb:5'), finding('f2', explanation: 'app/models/shifted.rb:5')])

    assert_equal 'app/models/shifted.rb:5', result['findings'][0]['explanation']
    assert_equal "[app/models/shifted.rb:5](https://github.com/acme/shop/blob/#{repo.head}/app/models/shifted.rb#L5)", result['findings'][1]['explanation']
  end

  def test_other_fields_and_findings_are_untouched
    original = [finding('f1'), finding('f2', explanation: 'plain text', line: 9)]
    result, printed = link(original)

    assert_equal original, result['findings']
    assert_equal doc(original).reject { |key, _| key == 'findings' }, result.reject { |key, _| key == 'findings' }
    assert_equal "0 links in 0 findings written to #{out_file} (0 left unlinked)\n", printed
  end

  def test_missing_fields_are_not_added
    result, = link([finding('f1', explanation: 'lib/tasks/validate.rake')])

    refute result['findings'].first.key?('suggestion')
    refute result['findings'].first.key?('reproduction_steps')
  end

  def test_report_lists_links_and_unlinked_with_finding_and_field
    link([finding('f1', explanation: 'lib/tasks/validate.rake and missing/file.rb'), finding('f2', suggestion: '`KeyError` and `DupThing`', reproduction_steps: 'shared/_row.html.erb')], '--report', report_file)
    report = JSON.parse(File.read(report_file))

    assert_equal [{ 'ref' => 'lib/tasks/validate.rake', 'url' => main_blob('lib/tasks/validate.rake'), 'id' => 'f1', 'field' => 'explanation' }], report['links']
    assert_equal [{ 'ref' => 'missing/file.rb', 'reason' => 'not found', 'id' => 'f1', 'field' => 'explanation' },
                  { 'ref' => '`DupThing`', 'reason' => 'ambiguous: 2 candidates', 'id' => 'f2', 'field' => 'suggestion' },
                  { 'ref' => 'shared/_row.html.erb', 'reason' => 'ambiguous: 2 candidates', 'id' => 'f2', 'field' => 'reproduction_steps' }], report['unlinked'].reject { it['ref'] == '`KeyError`' }
  end

  def test_summary_counts_links_findings_and_unlinked
    _, printed = link([finding('f1', explanation: 'lib/tasks/validate.rake lib/tasks/validate.rake:2'), finding('f2', explanation: 'nothing'), finding('f3', explanation: 'invoice.rb:1 gone/away.rb')])

    assert_equal "3 links in 2 findings written to #{out_file} (1 left unlinked)\n", printed
  end

  def test_second_run_changes_nothing
    first, = link([finding('f1', explanation: 'lib/tasks/validate.rake:2 `FooBar`')])
    File.write(in_file, JSON.generate(first))
    capture_io { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', repo.head, '--base', repo.base, '--main', repo.main], github_for: github) }

    assert_equal first, JSON.parse(File.read(out_file))
  end

  def test_a_link_github_does_not_have_is_left_unlinked
    missing = ->(_path, ref) { raise GenerateReviewArtifact::GitHubError, "gh: No commit found for the ref #{ref} (HTTP 404)" }
    result, = link([finding('f1', explanation: 'lib/tasks/validate.rake:2')], '--report', report_file, github_for: github(contents: missing))

    assert_equal 'lib/tasks/validate.rake:2', result['findings'].first['explanation']
    assert_equal [{ 'ref' => 'lib/tasks/validate.rake:2', 'reason' => 'not on GitHub', 'id' => 'f1', 'field' => 'explanation' }], JSON.parse(File.read(report_file))['unlinked']
  end

  def test_a_link_whose_file_differs_on_github_is_left_unlinked
    result, = link([finding('f1', explanation: 'lib/tasks/validate.rake:2')], '--report', report_file, github_for: github(contents: ->(_path, _ref) { { 'sha' => 'f' * 40 } }))

    assert_equal 'lib/tasks/validate.rake:2', result['findings'].first['explanation']
    assert_equal 'not on GitHub', JSON.parse(File.read(report_file))['unlinked'].first['reason']
  end

  def test_a_link_github_could_not_be_asked_about_is_left_unlinked
    failing = ->(_path, _ref) { raise GenerateReviewArtifact::GitHubError, 'gh: Server Error (HTTP 502)' }
    result, = link([finding('f1', explanation: 'lib/tasks/validate.rake:2')], '--report', report_file, github_for: github(contents: failing))

    assert_equal 'lib/tasks/validate.rake:2', result['findings'].first['explanation']
    assert_equal 'could not check GitHub', JSON.parse(File.read(report_file))['unlinked'].first['reason']
  end

  def test_github_is_asked_once_per_file_and_commit
    asked = []
    contents = lambda do |path, ref|
      asked << [path, ref]
      { 'sha' => `git --git-dir #{repo.git_dir} rev-parse #{ref}:#{path}`.strip }
    end
    link([finding('f1', explanation: 'lib/tasks/validate.rake:2 and lib/tasks/validate.rake:3'), finding('f2', suggestion: 'see lib/tasks/validate.rake')], github_for: github(contents:))

    assert_equal [['lib/tasks/validate.rake', repo.main]], asked
  end

  def test_main_is_optional
    File.write(in_file, JSON.generate(doc([finding('f1', explanation: 'lib/tasks/validate.rake')])))
    capture_io { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', repo.head, '--base', repo.base], github_for: github) }

    assert_includes JSON.parse(File.read(out_file))['findings'].first['explanation'], "/blob/#{repo.head}/lib/tasks/validate.rake"
  end

  def test_unknown_option_is_refused
    File.write(in_file, JSON.generate(doc([finding('f1')])))

    assert_raises(Refused) { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', repo.head, '--base', repo.base, '--bogus', 'x'], github_for: github) }
  end

  def test_missing_required_options_are_refused
    error = assert_raises(Refused) { FindingsLink.run(['--findings', in_file, '--out', out_file], github_for: github) }

    assert_includes error.message, 'findings link --findings'
  end

  def test_unknown_head_is_refused_and_nothing_is_written
    File.write(in_file, JSON.generate(doc([finding('f1')])))

    assert_raises(Refused) { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', '1' * 40, '--base', repo.base], github_for: github) }
    refute File.exist?(out_file)
  end

  def test_missing_findings_file_is_refused
    assert_raises(Refused) { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', repo.head, '--base', repo.base], github_for: github) }
  end

  def test_findings_without_a_repo_are_refused
    File.write(in_file, JSON.generate(doc([finding('f1')]).merge('pr' => { 'number' => 7 })))

    assert_raises(Refused) { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', repo.head, '--base', repo.base], github_for: github) }
  end

  def test_invalid_findings_are_refused_before_writing
    File.write(in_file, JSON.generate(doc([finding('f1', label: 'bogus')])))

    assert_raises(Refused) { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', repo.head, '--base', repo.base], github_for: github) }
    refute File.exist?(out_file)
  end

  def github(tip: repo.main, contents: nil)
    pulls = { 'head' => { 'sha' => repo.head }, 'base' => { 'sha' => tip } }
    compare = { 'merge_base_commit' => { 'sha' => repo.base } }
    contents ||= ->(path, ref) { { 'sha' => `git --git-dir #{repo.git_dir} rev-parse #{ref}:#{path}`.strip } }
    fake = Object.new
    fake.define_singleton_method(:rest) do |request|
      next pulls if request == 'pulls/7'
      next compare unless request.start_with?('contents/')

      path, ref = request.delete_prefix('contents/').split('?ref=')
      contents.call(path, ref)
    end
    ->(_repo) { fake }
  end

  def checkout(dir = repo.dir)
    state = GenerateReviewArtifact::State.new('acme/shop/7').dir
    FileUtils.mkdir_p(state)
    File.write(File.join(state, 'checkout.json'), JSON.generate('dir' => dir))
  end

  def link_by_key(findings, github_for: github)
    File.write(in_file, JSON.generate(doc(findings)))
    capture_io { FindingsLink.run(['--findings', in_file, '--out', out_file, '--key', 'acme/shop/7'], github_for:) }
    JSON.parse(File.read(out_file))
  end

  def test_key_takes_the_git_dir_and_shas_from_the_checkout_and_the_pull_request
    checkout
    result = link_by_key([finding('f1', explanation: 'lib/tasks/validate.rake:2')])

    assert_equal "[lib/tasks/validate.rake:2](#{main_blob('lib/tasks/validate.rake', '#L2')})", result['findings'].first['explanation']
  end

  def test_key_links_at_the_head_when_the_base_tip_is_not_in_the_git_dir
    checkout
    result = link_by_key([finding('f1', explanation: 'lib/tasks/validate.rake:2')], github_for: github(tip: 'f' * 40))

    assert_equal "[lib/tasks/validate.rake:2](https://github.com/acme/shop/blob/#{repo.head}/lib/tasks/validate.rake#L2)", result['findings'].first['explanation']
  end

  def test_key_links_a_round_findings_file_without_a_pr
    checkout
    File.write(in_file, JSON.generate('findings' => [finding('r1-f1', explanation: 'lib/tasks/validate.rake:2')]))
    capture_io { FindingsLink.run(['--findings', in_file, '--out', out_file, '--key', 'acme/shop/7'], github_for: github) }
    result = JSON.parse(File.read(out_file))

    refute result.key?('pr')
    assert_equal "[lib/tasks/validate.rake:2](#{main_blob('lib/tasks/validate.rake', '#L2')})", result['findings'].first['explanation']
  end

  def repro_commit
    blob = Open3.capture2('git', '--git-dir', repo.git_dir, 'hash-object', '-w', '--stdin', stdin_data: "a\nb\nc\n").first.strip
    tree = Open3.capture2('git', '--git-dir', repo.git_dir, 'mktree', stdin_data: "100644 blob #{blob}\trepro_total_spec.rb\n").first.strip
    CodeLinksFixture.git(repo.dir, 'commit-tree', tree, '-p', repo.base, '-m', 'repro')
  end

  def write_repro_state(sha)
    root = File.join(GenerateReviewArtifact::State.new('acme/shop/7').dir, 'repro')
    FileUtils.mkdir_p(File.join(root, 'f2'))
    File.write(File.join(root, 'f1.json'), JSON.generate('finding' => 'f1', 'published' => [{ 'sha' => sha, 'branch' => 'repro/7/f1-1', 'files' => ['repro_total_spec.rb'] }]))
    File.write(File.join(root, 'f2', 'meta.json'), JSON.generate('finding' => 'f2', 'spec_path' => 'spec/draft_spec.rb'))
  end

  def test_key_passes_the_published_and_unpublished_repro_specs_to_the_links
    sha = repro_commit
    write_repro_state(sha)
    checkout
    result = link_by_key([finding('f1', explanation: 'repro_total_spec.rb:2 and spec/draft_spec.rb and spec/other_spec.rb')])

    assert_equal "[repro_total_spec.rb:2](https://github.com/acme/shop/blob/#{sha}/repro_total_spec.rb#L2) and spec/draft_spec.rb and spec/other_spec.rb", result['findings'].first['explanation']
  end

  def test_repro_data_lists_published_entries_and_the_spec_paths_of_unpublished_repros
    write_repro_state('a' * 40)

    assert_equal({ 'published' => [{ 'id' => 'f1', 'sha' => 'a' * 40, 'files' => ['repro_total_spec.rb'] }], 'unpublished' => ['spec/draft_spec.rb'] }, FindingsLink.repro_data(GenerateReviewArtifact::State.new('acme/shop/7')))
  end

  def test_explicit_shas_pass_no_repro_data
    write_repro_state(repro_commit)
    result, = link([finding('f1', explanation: 'repro_total_spec.rb:2')])

    assert_equal 'repro_total_spec.rb:2', result['findings'].first['explanation']
  end

  def test_key_falls_back_to_the_local_dir_when_the_checkout_has_no_git_directory
    checkout(File.join(@tmp, 'gone-workspace'))
    config_home = ENV.fetch('XDG_CONFIG_HOME', nil)
    ENV['XDG_CONFIG_HOME'] = File.join(@tmp, 'config')
    FileUtils.mkdir_p(File.join(@tmp, 'config', 'pr-review-page'))
    File.write(File.join(@tmp, 'config', 'pr-review-page', 'config.json'), JSON.generate('repos' => { 'acme/shop' => { 'local_dir' => repo.dir } }))

    result = link_by_key([finding('f1', explanation: 'lib/tasks/validate.rake:2')])

    assert_equal "[lib/tasks/validate.rake:2](#{main_blob('lib/tasks/validate.rake', '#L2')})", result['findings'].first['explanation']
  ensure
    config_home ? ENV['XDG_CONFIG_HOME'] = config_home : ENV.delete('XDG_CONFIG_HOME')
  end

  def test_key_without_a_checkout_is_refused
    File.write(in_file, JSON.generate(doc([finding('f1')])))
    error = assert_raises(Refused) { FindingsLink.run(['--findings', in_file, '--out', out_file, '--key', 'acme/shop/7'], github_for: github) }

    assert_equal 'no checkout for acme/shop/7; run checkout up acme/shop/7 first', error.message
  end

  def test_key_with_explicit_shas_is_refused
    File.write(in_file, JSON.generate(doc([finding('f1')])))
    error = assert_raises(Refused) { FindingsLink.run(['--findings', in_file, '--out', out_file, '--key', 'acme/shop/7', '--head', repo.head], github_for: github) }

    assert_equal FindingsLink::USAGE, error.message
  end

  def gem_repo = CodeLinksGemFixture.repo

  def link_with_gems(fetcher, github_for, text, repo: gem_repo, commit: repo.head)
    File.write(in_file, JSON.generate(doc([finding('g1', commit:, explanation: text)])))
    capture_io { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', repo.head, '--base', repo.base, '--report', report_file], github_for:, gem_fetcher: fetcher) }
    JSON.parse(File.read(out_file))['findings'].first['explanation']
  end

  def clients_by_repo(asked, sha_of: ->(_path) { GenerateReviewArtifact::GemIndex.blob_sha(GemArchiveFixture::ERROR_SOURCE) })
    lambda do |name|
      client = Object.new
      client.define_singleton_method(:rest) do |request|
        asked << [name, request]
        { 'sha' => sha_of.call(request) }
      end
      client
    end
  end

  def test_a_gem_constant_is_linked_and_checked_against_the_gem_repository
    asked = []
    text = link_with_gems(GemArchiveFixture.faraday_fetcher, clients_by_repo(asked), 'raised `Faraday::ConnectionFailed`')

    assert_equal "raised [`Faraday::ConnectionFailed`](https://github.com/lostisland/faraday/blob/#{'a' * 40}/lib/faraday/error.rb#L5)", text
    assert_equal [['lostisland/faraday', "contents/lib/faraday/error.rb?ref=#{'a' * 40}"]], asked
  end

  def test_a_gem_link_github_does_not_have_is_left_unlinked
    text = link_with_gems(GemArchiveFixture.faraday_fetcher, clients_by_repo([], sha_of: ->(_path) { 'f' * 40 }), 'raised Faraday::ConnectionFailed')

    assert_equal 'raised Faraday::ConnectionFailed', text
    assert_equal [{ 'ref' => 'Faraday::ConnectionFailed', 'reason' => 'not on GitHub', 'id' => 'g1', 'field' => 'explanation' }], JSON.parse(File.read(report_file))['unlinked']
  end

  def test_the_gem_cache_lives_under_the_cache_home
    link_with_gems(GemArchiveFixture.faraday_fetcher, clients_by_repo([]), 'Faraday::ConnectionFailed')

    assert_equal ["github/lostisland/faraday/#{'a' * 40}.json", 'rubygems/faraday-2.14.0.json'], Dir.glob('**/*.json', base: File.join(@tmp, 'cache', 'pr-review-page', 'gems')).sort
  end

  def test_without_a_gemfile_lock_no_gem_fetch_happens
    fetcher = GemArchiveFixture.faraday_fetcher
    text = link_with_gems(fetcher, github, 'raised Faraday::ConnectionFailed', repo:, commit: repo.head)

    assert_equal 'raised Faraday::ConnectionFailed', text
    assert_empty fetcher.calls
  end

  def test_impact_is_linked_in_findings_json_mode
    result, = link([finding('f1', impact: 'breaks lib/tasks/validate.rake:2')])

    assert_equal "breaks [lib/tasks/validate.rake:2](#{main_blob('lib/tasks/validate.rake', '#L2')})", result['findings'].first['impact']
  end

  KEY = 'acme/shop/7'.freeze

  def validate_link(anchor = '') = "[lib/tasks/validate.rake#{anchor.empty? ? '' : ":#{anchor.delete_prefix('#L')}"}](#{main_blob('lib/tasks/validate.rake', anchor)})"

  def page_finding(id, **extra)
    finding(id, source: 'claude', explanation: 'lib/tasks/validate.rake:2 explanation', suggestion: 'lib/tasks/validate.rake:3 suggestion', reproduction_steps: '1. open lib/tasks/validate.rake',
                impact: 'impact lib/tasks/validate.rake:2', root_cause: 'cause in lib/tasks/validate.rake:3', body: 'lib/tasks/validate.rake:2 body', claude_body: nil, **extra)
  end

  def old_page_finding(id, **extra)
    page_finding(id).except('explanation').merge('discussion' => 'lib/tasks/validate.rake:2 discussion', 'body' => 'lib/tasks/validate.rake:2 draft', 'claude_body' => 'lib/tasks/validate.rake:2 draft').merge(extra.transform_keys(&:to_s))
  end

  def page_thread(commit: repo.head)
    { 'anchor' => { 'kind' => 'line', 'commit' => commit, 'path' => 'lib/tasks/validate.rake', 'end' => 3 },
      'messages' => [{ 'who' => 'reviewer', 'text' => 'is lib/tasks/validate.rake:2 right?', 'at' => 'a' }, { 'who' => 'claude', 'text' => 'yes, see lib/tasks/validate.rake:2', 'at' => 'b' }] }
  end

  def page_site(docs)
    FakeSite.new.tap do |site|
      site.put_page(KEY, {})
      docs.each { |path, data| site.touch(KEY, path, data) }
    end
  end

  def run_page(site, *extra, github_for: github)
    checkout
    capture_io { FindingsLink.run(['--key', KEY, '--page', *extra], site:, github_for:) }.first
  end

  def data_of(site, path) = site.doc(KEY, *path.split('/', 2))['data']

  def test_page_mode_links_each_kind_of_doc_in_place
    site = page_site('findings/f1' => page_finding('f1'), 'threads/q-x' => page_thread, 'assess/r1-1' => { 'thread' => 'q-x', 'evidence' => 'see lib/tasks/validate.rake:2', 'draft_reply' => 'fixed in lib/tasks/validate.rake:3' })
    printed = run_page(site)
    finding = data_of(site, 'findings/f1')

    assert_equal "#{validate_link('#L2')} explanation", finding['explanation']
    assert_equal "#{validate_link('#L3')} suggestion", finding['suggestion']
    assert_equal "1. open #{validate_link}", finding['reproduction_steps']
    assert_equal "impact #{validate_link('#L2')}", finding['impact']
    assert_equal "cause in #{validate_link('#L3')}", finding['root_cause']
    assert_equal 'lib/tasks/validate.rake:2 body', finding['body']
    assert_nil finding['claude_body']
    assert_equal 'is lib/tasks/validate.rake:2 right?', data_of(site, 'threads/q-x')['messages'][0]['text']
    assert_equal({ 'who' => 'claude', 'text' => "yes, see #{validate_link('#L2')}", 'at' => 'b' }, data_of(site, 'threads/q-x')['messages'][1])
    assert_equal "see #{validate_link('#L2')}", data_of(site, 'assess/r1-1')['evidence']
    assert_equal "fixed in #{validate_link('#L3')}", data_of(site, 'assess/r1-1')['draft_reply']
    assert_equal "8 links in 3 docs (0 left unlinked)\n", printed
  end

  def test_page_mode_links_the_body_only_of_an_old_doc_whose_body_is_still_the_draft
    site = page_site('findings/f1' => old_page_finding('f1'), 'findings/f2' => old_page_finding('f2', body: 'lib/tasks/validate.rake:2 written by the reviewer'))
    run_page(site)

    assert_equal ["#{validate_link('#L2')} discussion", "#{validate_link('#L2')} draft", "#{validate_link('#L2')} draft"], data_of(site, 'findings/f1').values_at('discussion', 'body', 'claude_body')
    assert_equal ["#{validate_link('#L2')} discussion", 'lib/tasks/validate.rake:2 written by the reviewer', 'lib/tasks/validate.rake:2 draft'], data_of(site, 'findings/f2').values_at('discussion', 'body', 'claude_body')
  end

  def test_page_mode_writes_one_update_per_doc_with_only_the_changed_fields_and_the_version_read
    site = page_site('findings/f1' => page_finding('f1', suggestion: 'plain'), 'assess/r1-1' => { 'thread' => 'q-x', 'evidence' => 'plain', 'draft_reply' => 'fixed in lib/tasks/validate.rake:3' })
    run_page(site)

    assert_equal [[{ 'op' => 'update', 'collection' => 'findings', 'id' => 'f1', 'if_version' => 1,
                     'data' => { 'explanation' => "#{validate_link('#L2')} explanation", 'reproduction_steps' => "1. open #{validate_link}", 'impact' => "impact #{validate_link('#L2')}",
                                 'root_cause' => "cause in #{validate_link('#L3')}" } }],
                  [{ 'op' => 'update', 'collection' => 'assess', 'id' => 'r1-1', 'if_version' => 1, 'data' => { 'draft_reply' => "fixed in #{validate_link('#L3')}" } }]], site.writes
  end

  def test_page_mode_resolves_short_references_against_the_finding_file_and_the_thread_anchor_file
    site = page_site('findings/f1' => page_finding('f1', explanation: 'breaks at :2'), 'threads/q-x' => page_thread.tap { it['messages'][1]['text'] = 'yes, line 3' }, 'assess/r1-1' => { 'thread' => 'q-x', 'evidence' => 'at :2', 'draft_reply' => 'plain' })
    run_page(site)

    assert_equal "breaks at [:2](#{main_blob('lib/tasks/validate.rake', '#L2')})", data_of(site, 'findings/f1')['explanation']
    assert_equal "yes, [line 3](#{main_blob('lib/tasks/validate.rake', '#L3')})", data_of(site, 'threads/q-x')['messages'][1]['text']
    assert_equal 'at :2', data_of(site, 'assess/r1-1')['evidence']
  end

  def test_page_mode_links_a_thread_message_at_the_anchor_commit
    site = page_site('threads/q-x' => page_thread(commit: repo.first).tap { it['messages'][1]['text'] = 'see app/models/shifted.rb:5' }, 'threads/q-y' => page_thread.tap { it.delete('anchor'); it['messages'][1]['text'] = 'see app/models/shifted.rb:5' })
    run_page(site)

    assert_equal 'see app/models/shifted.rb:5', data_of(site, 'threads/q-x')['messages'][1]['text']
    assert_equal "see [app/models/shifted.rb:5](https://github.com/acme/shop/blob/#{repo.head}/app/models/shifted.rb#L5)", data_of(site, 'threads/q-y')['messages'][1]['text']
  end

  def test_page_mode_skips_reviewer_github_finalized_and_posted_findings_and_posted_assessments
    docs = { 'findings/f1' => page_finding('f1', source: 'reviewer'), 'findings/f2' => page_finding('f2', source: 'github'), 'findings/f3' => page_finding('f3', finalized: true),
             'findings/f4' => page_finding('f4'), 'gh/f4' => { 'state' => 'posted' }, 'findings/f5' => page_finding('f5'), 'gh/f5' => { 'state' => 'pending' },
             'assess/r1-1' => { 'evidence' => 'lib/tasks/validate.rake', 'draft_reply' => 'lib/tasks/validate.rake' }, 'gh_reply/r1-1' => { 'state' => 'posted' },
             'assess/r1-2' => { 'evidence' => 'lib/tasks/validate.rake', 'draft_reply' => 'plain' }, 'gh_reply/r1-2' => { 'state' => 'pending' } }
    site = page_site(docs)
    run_page(site)

    assert_equal %w[findings/f5 assess/r1-2], site.writes.flatten.map { "#{it['collection']}/#{it['id']}" }
    %w[findings/f1 findings/f2 findings/f3 findings/f4 assess/r1-1].each { assert_equal docs[it], data_of(site, it) }
  end

  def test_a_version_conflict_is_reported_and_the_other_docs_are_still_written
    site = page_site('findings/f1' => page_finding('f1'), 'threads/q-x' => page_thread, 'assess/r1-1' => { 'draft_reply' => 'lib/tasks/validate.rake' })
    site.before_write = -> { site.touch(KEY, 'findings/f1', page_finding('f1', explanation: 'edited meanwhile')) }
    printed = run_page(site, '--report', report_file)

    assert_equal 'edited meanwhile', data_of(site, 'findings/f1')['explanation']
    assert_includes data_of(site, 'threads/q-x')['messages'][1]['text'], 'github.com'
    assert_includes data_of(site, 'assess/r1-1')['draft_reply'], 'github.com'
    assert_equal "2 links in 2 docs (0 left unlinked)\nfindings/f1 changed meanwhile; run it again\n", printed
    report = JSON.parse(File.read(report_file))

    assert_equal 2, report['links'].size
    assert_equal ['findings/f1'], report['conflicts'].map { it['doc'] }
    refute(report['links'].any? { it['doc'] == 'findings/f1' })
  end

  def test_dry_run_writes_nothing_and_prints_the_same_summary
    site = page_site('findings/f1' => page_finding('f1'), 'assess/r1-1' => { 'draft_reply' => 'lib/tasks/validate.rake gone/away.rb' })
    printed = run_page(site, '--dry-run', '--report', report_file)

    assert_empty site.writes
    assert_equal page_finding('f1'), data_of(site, 'findings/f1')
    assert_equal "6 links in 2 docs (1 left unlinked) (dry run)\n", printed
    report = JSON.parse(File.read(report_file))

    assert_equal [{ 'ref' => 'gone/away.rb', 'reason' => 'not found', 'doc' => 'assess/r1-1', 'field' => 'draft_reply' }], report['unlinked']
    assert_equal %w[findings/f1 assess/r1-1], report['links'].map { it['doc'] }.uniq
    assert_includes report['links'].select { it['doc'] == 'findings/f1' }.map { it['field'] }, 'root_cause'
  end

  def test_a_second_page_run_changes_nothing
    site = page_site('findings/f1' => page_finding('f1'), 'threads/q-x' => page_thread, 'assess/r1-1' => { 'draft_reply' => 'lib/tasks/validate.rake:2' })
    run_page(site)
    written = site.writes.size
    printed = run_page(site)

    assert_equal written, site.writes.size
    assert_equal "0 links in 0 docs (0 left unlinked)\n", printed
  end

  def test_page_mode_needs_a_key_and_refuses_the_findings_json_options
    site = page_site({})

    assert_equal FindingsLink::USAGE, assert_raises(Refused) { FindingsLink.run(['--page'], site:, github_for: github) }.message
    %w[--findings --out --git-dir --head --base --main].each do |flag|
      assert_raises(Refused, flag) { FindingsLink.run(['--key', KEY, '--page', flag, 'x'], site:, github_for: github) }
    end
    assert_raises(Refused) { FindingsLink.run(['--key', KEY, '--page', 'stray'], site:, github_for: github) }
    assert_empty site.writes
  end

  def test_dry_run_without_page_is_refused
    assert_raises(Refused) { FindingsLink.run(['--findings', in_file, '--out', out_file, '--key', KEY, '--dry-run'], github_for: github) }
  end

  def test_page_mode_without_a_checkout_is_refused
    error = assert_raises(Refused) { FindingsLink.run(['--key', KEY, '--page'], site: page_site({}), github_for: github) }

    assert_equal 'no checkout for acme/shop/7; run checkout up acme/shop/7 first', error.message
  end

  def test_link_answer_links_at_the_threads_anchor_commit_else_the_head
    checkout
    site = page_site('threads/q-x' => page_thread(commit: repo.first), 'threads/q-y' => page_thread.tap { it.delete('anchor') })
    text = 'see app/models/shifted.rb:5'

    assert_equal text, FindingsLink.link_answer(site, KEY, 'q-x', text, github_for: github)
    assert_equal "see [app/models/shifted.rb:5](https://github.com/acme/shop/blob/#{repo.head}/app/models/shifted.rb#L5)", FindingsLink.link_answer(site, KEY, 'q-y', text, github_for: github)
  end

  def test_link_answer_resolves_short_references_against_the_threads_anchor_file
    checkout
    site = page_site('threads/q-x' => page_thread, 'threads/q-y' => page_thread.tap { it.delete('anchor') })

    assert_equal "see [line 2](#{main_blob('lib/tasks/validate.rake', '#L2')})", FindingsLink.link_answer(site, KEY, 'q-x', 'see line 2', github_for: github)
    assert_equal 'see line 2', FindingsLink.link_answer(site, KEY, 'q-y', 'see line 2', github_for: github)
  end

  def test_an_answer_is_written_unchanged_with_a_note_when_linking_cannot_run
    site = page_site('threads/q-x' => page_thread)
    text = nil
    _, err = capture_io { text = FindingsLink.link_answer(site, KEY, 'q-x', 'see lib/tasks/validate.rake:2', github_for: github) }
    capture_io { GenerateReviewArtifact::Commands.answer(site, KEY, 'q-x', text) }

    assert_equal "not linked: no checkout for acme/shop/7; run checkout up acme/shop/7 first\n", err
    assert_equal 'see lib/tasks/validate.rake:2', data_of(site, 'threads/q-x')['messages'].last['text']
  end

  def test_linking_that_raises_never_fails_an_answer
    checkout
    broken = ->(_repo) { raise GenerateReviewArtifact::GitHubError, 'gh: boom' }
    text = nil
    _, err = capture_io { text = FindingsLink.link_answer(page_site('threads/q-x' => page_thread), KEY, 'q-x', 'see lib/tasks/validate.rake:2', github_for: broken) }

    assert_equal 'see lib/tasks/validate.rake:2', text
    assert_equal "not linked: gh: boom\n", err
  end

  def test_an_answer_for_a_missing_thread_is_left_to_the_answer_command
    checkout

    assert_equal 'text', FindingsLink.link_answer(page_site({}), KEY, 'nope', 'text', github_for: github)
  end
end

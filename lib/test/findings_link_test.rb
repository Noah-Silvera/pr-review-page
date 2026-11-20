require_relative 'code_links_fixture'
require_relative 'code_links_gem_fixture'
require_relative 'gem_archive_fixture'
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
      'subject' => "see lib/tasks/validate.rake #{id}", 'discussion' => "discussion #{id}", 'impact' => "impact lib/tasks/validate.rake #{id}", 'behavior_claim' => false }.merge(extra.transform_keys(&:to_s))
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

  def test_discussion_suggestion_and_reproduction_steps_are_rewritten
    result, printed = link([finding('f1', discussion: 'lib/tasks/validate.rake:2 breaks', suggestion: 'use `FooBar` instead', reproduction_steps: '1. open spree/admin/x/_form.html.erb:64')])
    rewritten = result['findings'].first

    assert_equal "[lib/tasks/validate.rake:2](#{main_blob('lib/tasks/validate.rake', '#L2')}) breaks", rewritten['discussion']
    assert_equal "use [`FooBar`](#{main_blob('app/models/foo_bar.rb', '#L3')}) instead", rewritten['suggestion']
    assert_equal "1. open [spree/admin/x/_form.html.erb:64](#{main_blob('app/views/spree/admin/x/_form.html.erb', '#L64')})", rewritten['reproduction_steps']
    assert_equal "3 links in 1 findings written to #{out_file} (0 left unlinked)\n", printed
  end

  def test_each_finding_is_linked_at_its_own_commit
    result, = link([finding('f1', commit: repo.first, discussion: 'app/models/shifted.rb:5'), finding('f2', discussion: 'app/models/shifted.rb:5')])

    assert_equal 'app/models/shifted.rb:5', result['findings'][0]['discussion']
    assert_equal "[app/models/shifted.rb:5](https://github.com/acme/shop/blob/#{repo.head}/app/models/shifted.rb#L5)", result['findings'][1]['discussion']
  end

  def test_other_fields_and_findings_are_untouched
    original = [finding('f1'), finding('f2', discussion: 'plain text', line: 9)]
    result, printed = link(original)

    assert_equal original, result['findings']
    assert_equal doc(original).reject { |key, _| key == 'findings' }, result.reject { |key, _| key == 'findings' }
    assert_equal "0 links in 0 findings written to #{out_file} (0 left unlinked)\n", printed
  end

  def test_missing_fields_are_not_added
    result, = link([finding('f1', discussion: 'lib/tasks/validate.rake')])

    refute result['findings'].first.key?('suggestion')
    refute result['findings'].first.key?('reproduction_steps')
  end

  def test_report_lists_links_and_unlinked_with_finding_and_field
    link([finding('f1', discussion: 'lib/tasks/validate.rake and missing/file.rb'), finding('f2', suggestion: '`KeyError` and `DupThing`', reproduction_steps: 'shared/_row.html.erb')], '--report', report_file)
    report = JSON.parse(File.read(report_file))

    assert_equal [{ 'ref' => 'lib/tasks/validate.rake', 'url' => main_blob('lib/tasks/validate.rake'), 'id' => 'f1', 'field' => 'discussion' }], report['links']
    assert_equal [{ 'ref' => 'missing/file.rb', 'reason' => 'not found', 'id' => 'f1', 'field' => 'discussion' },
                  { 'ref' => '`DupThing`', 'reason' => 'ambiguous: 2 candidates', 'id' => 'f2', 'field' => 'suggestion' },
                  { 'ref' => 'shared/_row.html.erb', 'reason' => 'ambiguous: 2 candidates', 'id' => 'f2', 'field' => 'reproduction_steps' }], report['unlinked'].reject { it['ref'] == '`KeyError`' }
  end

  def test_summary_counts_links_findings_and_unlinked
    _, printed = link([finding('f1', discussion: 'lib/tasks/validate.rake lib/tasks/validate.rake:2'), finding('f2', discussion: 'nothing'), finding('f3', discussion: 'invoice.rb:1 gone/away.rb')])

    assert_equal "3 links in 2 findings written to #{out_file} (1 left unlinked)\n", printed
  end

  def test_second_run_changes_nothing
    first, = link([finding('f1', discussion: 'lib/tasks/validate.rake:2 `FooBar`')])
    File.write(in_file, JSON.generate(first))
    capture_io { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', repo.head, '--base', repo.base, '--main', repo.main], github_for: github) }

    assert_equal first, JSON.parse(File.read(out_file))
  end

  def test_a_link_github_does_not_have_is_left_unlinked
    missing = ->(_path, ref) { raise GenerateReviewArtifact::GitHubError, "gh: No commit found for the ref #{ref} (HTTP 404)" }
    result, = link([finding('f1', discussion: 'lib/tasks/validate.rake:2')], '--report', report_file, github_for: github(contents: missing))

    assert_equal 'lib/tasks/validate.rake:2', result['findings'].first['discussion']
    assert_equal [{ 'ref' => 'lib/tasks/validate.rake:2', 'reason' => 'not on GitHub', 'id' => 'f1', 'field' => 'discussion' }], JSON.parse(File.read(report_file))['unlinked']
  end

  def test_a_link_whose_file_differs_on_github_is_left_unlinked
    result, = link([finding('f1', discussion: 'lib/tasks/validate.rake:2')], '--report', report_file, github_for: github(contents: ->(_path, _ref) { { 'sha' => 'f' * 40 } }))

    assert_equal 'lib/tasks/validate.rake:2', result['findings'].first['discussion']
    assert_equal 'not on GitHub', JSON.parse(File.read(report_file))['unlinked'].first['reason']
  end

  def test_a_link_github_could_not_be_asked_about_is_left_unlinked
    failing = ->(_path, _ref) { raise GenerateReviewArtifact::GitHubError, 'gh: Server Error (HTTP 502)' }
    result, = link([finding('f1', discussion: 'lib/tasks/validate.rake:2')], '--report', report_file, github_for: github(contents: failing))

    assert_equal 'lib/tasks/validate.rake:2', result['findings'].first['discussion']
    assert_equal 'could not check GitHub', JSON.parse(File.read(report_file))['unlinked'].first['reason']
  end

  def test_github_is_asked_once_per_file_and_commit
    asked = []
    contents = lambda do |path, ref|
      asked << [path, ref]
      { 'sha' => `git --git-dir #{repo.git_dir} rev-parse #{ref}:#{path}`.strip }
    end
    link([finding('f1', discussion: 'lib/tasks/validate.rake:2 and lib/tasks/validate.rake:3'), finding('f2', suggestion: 'see lib/tasks/validate.rake')], github_for: github(contents:))

    assert_equal [['lib/tasks/validate.rake', repo.main]], asked
  end

  def test_main_is_optional
    File.write(in_file, JSON.generate(doc([finding('f1', discussion: 'lib/tasks/validate.rake')])))
    capture_io { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', repo.head, '--base', repo.base], github_for: github) }

    assert_includes JSON.parse(File.read(out_file))['findings'].first['discussion'], "/blob/#{repo.head}/lib/tasks/validate.rake"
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
    result = link_by_key([finding('f1', discussion: 'lib/tasks/validate.rake:2')])

    assert_equal "[lib/tasks/validate.rake:2](#{main_blob('lib/tasks/validate.rake', '#L2')})", result['findings'].first['discussion']
  end

  def test_key_links_at_the_head_when_the_base_tip_is_not_in_the_git_dir
    checkout
    result = link_by_key([finding('f1', discussion: 'lib/tasks/validate.rake:2')], github_for: github(tip: 'f' * 40))

    assert_equal "[lib/tasks/validate.rake:2](https://github.com/acme/shop/blob/#{repo.head}/lib/tasks/validate.rake#L2)", result['findings'].first['discussion']
  end

  def test_key_links_a_round_findings_file_without_a_pr
    checkout
    File.write(in_file, JSON.generate('findings' => [finding('r1-f1', discussion: 'lib/tasks/validate.rake:2')]))
    capture_io { FindingsLink.run(['--findings', in_file, '--out', out_file, '--key', 'acme/shop/7'], github_for: github) }
    result = JSON.parse(File.read(out_file))

    refute result.key?('pr')
    assert_equal "[lib/tasks/validate.rake:2](#{main_blob('lib/tasks/validate.rake', '#L2')})", result['findings'].first['discussion']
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
    File.write(in_file, JSON.generate(doc([finding('g1', commit:, discussion: text)])))
    capture_io { FindingsLink.run(['--findings', in_file, '--out', out_file, '--git-dir', repo.git_dir, '--head', repo.head, '--base', repo.base, '--report', report_file], github_for:, gem_fetcher: fetcher) }
    JSON.parse(File.read(out_file))['findings'].first['discussion']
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
    assert_equal [{ 'ref' => 'Faraday::ConnectionFailed', 'reason' => 'not on GitHub', 'id' => 'g1', 'field' => 'discussion' }], JSON.parse(File.read(report_file))['unlinked']
  end

  def test_the_gem_cache_lives_under_the_cache_home
    link_with_gems(GemArchiveFixture.faraday_fetcher, clients_by_repo([]), 'Faraday::ConnectionFailed')

    assert_equal ["github/lostisland/faraday/#{'a' * 40}.json", 'rubygems/faraday-2.14.0.json'], Dir.glob('**/*.json', base: File.join(@tmp, 'cache', 'framework-review-page', 'gems')).sort
  end

  def test_without_a_gemfile_lock_no_gem_fetch_happens
    fetcher = GemArchiveFixture.faraday_fetcher
    text = link_with_gems(fetcher, github, 'raised Faraday::ConnectionFailed', repo:, commit: repo.head)

    assert_equal 'raised Faraday::ConnectionFailed', text
    assert_empty fetcher.calls
  end
end

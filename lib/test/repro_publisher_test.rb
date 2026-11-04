require_relative 'repro_fixture'
require_relative '../repro_publisher'
require_relative '../store'
require_relative '../sync'

module PublisherHelpers
  include ReproFixture

  Publisher = GenerateReviewArtifact::ReproPublisher
  Error = GenerateReviewArtifact::ReproPublisherError
  TERMS_ENV = 'GENERATE_REVIEW_ARTIFACT_LOCAL_TERMS'.freeze

  def setup_publisher
    setup_repro
    @saved_terms = ENV.delete(TERMS_ENV)
    @bare = File.join(@tmp, 'origin.git')
    sh('git', 'init', '-q', '--bare', '-b', 'main', @bare)
  end

  def teardown_publisher
    @saved_terms ? ENV[TERMS_ENV] = @saved_terms : ENV.delete(TERMS_ENV)
    teardown_repro
  end

  def publisher(login: -> { 'alice' }) = Publisher.new('acme/shop', start: @root, login:)

  def configure(publish = {}, extra = {}) = auto_config(publish: { 'branch_prefix' => 'alice/repro/' }.merge(publish), **extra)

  def make_record(title: 'The total is off', spec: "want lib.txt=v1\n", claim: 'It breaks when the total rounds.', extra: [])
    claim_file = spec_file("#{claim}\n", 'claim.txt')
    new_repro('alpha', spec:, extra: ['--claim-file', claim_file, *(title ? ['--title', title] : []), *extra])
    rcommand('run', KEY, 'alpha', '--on', @shas[1], *(extra.include?('--without-patch') ? ['--without'] : []))
    assert_equal 0, @exit
  end

  def update_record(**changes)
    path = File.join(@state.dir, 'repro', 'alpha.json')
    File.write(path, JSON.generate(JSON.parse(File.read(path)).merge(changes.transform_keys(&:to_s))))
  end

  def refuses(pattern, &block)
    error = assert_raises(Error, &block)
    assert_match pattern, error.message
    error
  end

  def origin_refs = sh('git', '--git-dir', @bare, 'for-each-ref', '--format=%(refname)').lines.map(&:strip)

  def cat(sha, path = nil) = sh('git', '--git-dir', git_store, 'cat-file', '-p', path ? "#{sha}:#{path}" : sha)

  def tree_of(sha) = sh('git', '--git-dir', git_store, 'ls-tree', '-r', '--name-only', sha).lines.map(&:strip)

  def git_store = File.join(@root, '.git')
end

class ReproPublisherTest < Minitest::Test
  include PublisherHelpers

  def setup
    setup_publisher
    @root = make_git_repo(origin: @bare)
    link_review(@root)
    push_origin
  end

  def teardown = teardown_publisher

  def push_origin(upto = @shas[2])
    sh('git', '-C', @root, 'push', '-q', 'origin', "#{upto}:refs/heads/main")
    sh('git', '-C', @root, 'fetch', '-q', 'origin')
  end

  def test_preview_twice_and_publish_give_the_same_commit
    configure
    make_record
    first = publisher.preview(7, 'alpha')
    second = publisher.preview(7, 'alpha')
    published = publisher.publish(7, 'alpha', first['sha'])

    assert_equal first, second
    assert_equal first['sha'], published['published'].first['sha']
    assert_equal first['sha'], sh('git', '--git-dir', @bare, 'rev-parse', 'refs/heads/alice/repro/7/alpha-1').strip
  end

  def test_the_preview_describes_the_branch_parent_files_and_runs
    configure
    make_record
    preview = publisher.preview(7, 'alpha')

    assert_equal %w[branch sha parent title message commit_url verdict runs files removal].sort, preview.keys.sort
    assert_equal ['alice/repro/7/alpha-1', @shas[1], 'The total is off', 'reproduced', nil], preview.values_at('branch', 'parent', 'title', 'verdict', 'removal')
    assert_equal "https://github.com/acme/shop/commit/#{preview['sha']}", preview['commit_url']
    assert_equal({ 'subject' => 'failed', 'parent' => 'passed', 'head' => 'failed' }, preview['runs'].transform_values { it['status'] })
    assert_equal @shas[1], preview['runs']['subject']['commit']
    assert_equal %w[spec/alpha_spec.rb repro-runs/subject.md repro-runs/parent.md repro-runs/head.md], preview['files'].map { it['path'] }
    assert_equal "https://github.com/acme/shop/blob/#{preview['sha']}/repro-runs/subject.md", preview['files'][1]['url']
    assert_equal sh('git', '--git-dir', git_store, 'rev-parse', "#{preview['sha']}:spec/alpha_spec.rb").strip, preview['files'][0]['blob']
  end

  def test_the_commit_is_the_subjects_tree_plus_the_spec_and_run_files
    configure
    make_record
    sha = publisher.preview(7, 'alpha')['sha']

    assert_equal [@shas[1]], sh('git', '--git-dir', git_store, 'rev-list', '--parents', '-n', '1', sha).split.drop(1)
    assert_equal ['fake_test.rb', 'legacy.txt', 'lib.txt', 'repro-runs/head.md', 'repro-runs/parent.md', 'repro-runs/subject.md', 'spec/alpha_spec.rb'], tree_of(sha)
    assert_equal "want lib.txt=v1\n", cat(sha, 'spec/alpha_spec.rb')
    assert_equal "v2\n", cat(sha, 'lib.txt')
    assert_equal GenerateReviewArtifact::RunFile.new(record, 'subject', repo_url: 'https://github.com/acme/shop').to_s, cat(sha, 'repro-runs/subject.md')
  end

  def test_author_committer_and_dates_are_the_repo_identity_and_the_records_time
    configure
    make_record
    sha = publisher.preview(7, 'alpha')['sha']
    at = Time.iso8601(record['at']).to_i

    assert_equal "Tester <tester@example.com> #{at} +0000", sh('git', '--git-dir', git_store, 'log', '-1', '--format=%an <%ae> %at +0000', sha).strip
    assert_equal "Tester <tester@example.com> #{at} +0000", sh('git', '--git-dir', git_store, 'log', '-1', '--format=%cn <%ce> %ct +0000', sha).strip
  end

  def test_the_message_has_title_claim_ran_line_hint_flags_and_the_repro_line
    configure
    make_record
    ran = record['runs'].except('x').map { |label, run| [label, run] }.to_h
    message = publisher.preview(7, 'alpha')['message']
    expected_ran = "Ran affected commit #{ran['subject']['commit'][0, 10]} failed (expected fail), " \
                   "parent of affected commit #{ran['parent']['commit'][0, 10]} passed (expected any), tip of PR #{ran['head']['commit'][0, 10]} failed."

    paragraphs = message.split("\n\n")
    assert_equal 'The total is off', paragraphs[0]
    assert_equal 'It breaks when the total rounds.', paragraphs[1]
    assert paragraphs[2].start_with?(expected_ran), paragraphs[2]
    assert_match(/Verdict: reproduced/, paragraphs[2])
    assert_equal "[skip ci]\nRepro: pr-7 alpha\n", paragraphs[3]
    assert_equal 4, paragraphs.size
  end

  def test_run_hints_for_git_use_the_display_command
    configure
    make_record
    ran = publisher.preview(7, 'alpha')['message'].split("\n\n")[2].lines.drop(1)

    assert_equal ["Run it with git:\n", 'git fetch origin alice/repro/7/alpha-1 && git switch --detach FETCH_HEAD && bin/test spec/alpha_spec.rb'], ran
  end

  def test_run_hints_for_git_and_jj
    configure('run_hints' => %w[git jj])
    make_record
    ran = publisher.preview(7, 'alpha')['message'].split("\n\n")[2].lines.drop(1)

    assert_equal "Run it with git or jj:\n", ran[0]
    assert_equal "git fetch origin alice/repro/7/alpha-1 && git switch --detach FETCH_HEAD && bin/test spec/alpha_spec.rb\n", ran[1]
    assert_equal 'jj git fetch -b alice/repro/7/alpha-1 && jj new alice/repro/7/alpha-1@origin && bin/test spec/alpha_spec.rb', ran[2]
  end

  def test_run_hints_without_a_display_command_show_only_the_fetch
    configure({ 'run_hints' => %w[git jj] }, display_command: nil)
    make_record
    ran = publisher.preview(7, 'alpha')['message'].split("\n\n")[2].lines.drop(1)

    assert_equal ["Run it with git or jj:\n", "git fetch origin alice/repro/7/alpha-1 && git switch --detach FETCH_HEAD\n", 'jj git fetch -b alice/repro/7/alpha-1 && jj new alice/repro/7/alpha-1@origin'], ran
  end

  def test_no_run_hints_leave_only_the_ran_line
    configure('run_hints' => [])
    make_record
    ran = publisher.preview(7, 'alpha')['message'].split("\n\n")[2]

    assert_equal 1, ran.lines.size
  end

  def test_skip_ci_false_drops_the_flag_and_trailers_come_last_in_order
    configure('skip_ci' => false, 'trailers' => ['Co-authored-by: Pat <pat@example.com>', 'Reviewed-with: tool'])
    make_record
    message = publisher.preview(7, 'alpha')['message']

    assert_equal "Repro: pr-7 alpha\nCo-authored-by: Pat <pat@example.com>\nReviewed-with: tool\n", message.split("\n\n").last
    refute_includes message, '[skip ci]'
  end

  def test_trailers_follow_skip_ci_and_the_repro_line
    configure('trailers' => ['Signed-off-by: Pat <pat@example.com>'])
    make_record

    assert_equal "[skip ci]\nRepro: pr-7 alpha\nSigned-off-by: Pat <pat@example.com>\n", publisher.preview(7, 'alpha')['message'].split("\n\n").last
  end

  def test_a_record_without_a_claim_has_no_claim_paragraph
    configure
    make_record(claim: 'placeholder')
    meta = File.join(@state.dir, 'repro', 'alpha', 'meta.json')
    File.write(meta, JSON.generate(JSON.parse(File.read(meta)).merge('claim' => nil)))

    assert_match(/\AThe total is off\n\nRan /, publisher.preview(7, 'alpha')['message'])
  end

  def test_a_missing_title_is_refused_with_the_command_to_set_it
    configure
    make_record(title: nil)

    refuses(%r{no title: repro edit acme/shop/7 alpha --title}) { publisher.preview(7, 'alpha') }
  end

  def test_the_gh_login_is_the_default_branch_prefix
    auto_config
    make_record
    calls = 0
    pub = publisher(login: -> { calls += 1; 'alice' })

    assert_equal 'alice/repro/7/alpha-1', pub.preview(7, 'alpha')['branch']
    pub.preview(7, 'alpha')
    assert_equal 1, calls
  end

  def test_a_configured_prefix_never_asks_for_the_login
    configure('branch_prefix' => 'team/r')
    make_record

    assert_equal 'team/r/7/alpha-1', publisher(login: -> { flunk 'asked' }).preview(7, 'alpha')['branch']
  end

  def test_a_failing_login_lookup_is_could_not_check
    auto_config
    make_record

    assert_raises(GenerateReviewArtifact::GitHubError) { publisher(login: -> { raise GenerateReviewArtifact::GitHubError, 'gh api user: offline' }).preview(7, 'alpha') }
  end

  def test_publish_pushes_the_branch_confirms_it_and_appends_to_published
    configure
    make_record
    sha = publisher.preview(7, 'alpha')['sha']
    result = publisher.publish(7, 'alpha', sha)
    entry = record['published'].first

    assert_equal result, record
    assert_equal ['refs/heads/alice/repro/7/alpha-1', 'refs/heads/main'], origin_refs.sort
    assert_equal [sha, 'alice/repro/7/alpha-1', @shas[1], 'The total is off', %w[spec/alpha_spec.rb repro-runs/subject.md repro-runs/parent.md repro-runs/head.md]],
                 entry.values_at('sha', 'branch', 'subject', 'title', 'files')
    assert_match(/\A\d{4}-\d\d-\d\dT[\d:]+Z\z/, entry['at'])
    assert_empty Dir.children(File.join(@state.dir, 'repro')).grep(/\A\.alpha\.json/)
  end

  def test_the_second_publish_takes_the_next_number_and_a_published_branch_is_never_moved
    configure
    make_record
    publisher.publish(7, 'alpha', publisher.preview(7, 'alpha')['sha'])
    before = sh('git', '--git-dir', @bare, 'rev-parse', 'refs/heads/alice/repro/7/alpha-1')
    update_record(at: (Time.iso8601(record['at']) + 60).utc.iso8601)
    second = publisher.preview(7, 'alpha')

    assert_equal 'alice/repro/7/alpha-2', second['branch']
    publisher.publish(7, 'alpha', second['sha'])
    assert_equal %w[alice/repro/7/alpha-1 alice/repro/7/alpha-2], record['published'].map { it['branch'] }
    assert_equal before, sh('git', '--git-dir', @bare, 'rev-parse', 'refs/heads/alice/repro/7/alpha-1')
  end

  def test_an_existing_branch_on_origin_is_refused_and_left_alone
    configure
    make_record
    sh('git', '-C', @root, 'push', '-q', 'origin', "#{@shas[0]}:refs/heads/alice/repro/7/alpha-1")
    sha = publisher.preview(7, 'alpha')['sha']

    refuses(%r{refs/heads/alice/repro/7/alpha-1 already exists on origin; a published branch is never moved}) { publisher.publish(7, 'alpha', sha) }
    assert_equal @shas[0], sh('git', '--git-dir', @bare, 'rev-parse', 'refs/heads/alice/repro/7/alpha-1').strip
    assert_nil record['published']
  end

  def test_publish_refuses_a_different_sha
    configure
    make_record

    refuses(/would be \h{40}, not the previewed #{'0' * 40}; preview again/) { publisher.publish(7, 'alpha', '0' * 40) }
    refuses(/40-character/) { publisher.publish(7, 'alpha', 'abc') }
    assert_equal ['refs/heads/main'], origin_refs
  end

  def test_a_failed_push_raises_push_failed_and_records_nothing
    configure
    make_record
    sha = publisher.preview(7, 'alpha')['sha']
    File.write(File.join(@bare, 'hooks', 'pre-receive'), "#!/bin/sh\necho no >&2\nexit 1\n")
    File.chmod(0o755, File.join(@bare, 'hooks', 'pre-receive'))

    assert_raises(Publisher::PushFailed) { publisher.publish(7, 'alpha', sha) }
    assert_nil record['published']
  end

  def test_the_checkouts_head_index_and_worktree_are_untouched
    configure
    make_record
    File.write(File.join(@root, 'lib.txt'), "dirty\n")
    File.write(File.join(@root, 'untracked.txt'), "u\n")
    File.write(File.join(@root, 'other.txt'), "staged\n")
    sh('git', '-C', @root, 'add', 'other.txt')
    snapshot = lambda do
      [sh('git', '-C', @root, 'rev-parse', 'HEAD'), File.binread(File.join(@root, '.git', 'index')), sh('git', '-C', @root, 'status', '--porcelain=v2'),
       Dir.children(@root).sort.to_h { [it, File.directory?(File.join(@root, it)) ? nil : File.binread(File.join(@root, it))] }.except('.git')]
    end
    before = snapshot.call
    sha = publisher.preview(7, 'alpha')['sha']
    publisher.publish(7, 'alpha', sha)

    assert_equal before, snapshot.call
  end

  def terms(*list)
    ENV[TERMS_ENV] = File.join(@tmp, 'terms.txt')
    File.write(ENV[TERMS_ENV], "# comment\n#{list.join("\n")}\n")
  end

  def test_a_local_term_in_the_spec_is_refused
    configure
    make_record
    terms('zzsecret')
    update_record(spec_text: "want lib.txt=v1 # zzsecret\n")

    refuses(/publish checks failed: spec\/alpha_spec\.rb: contains 'zzsecret', which is on the local terms list/) { publisher.preview(7, 'alpha') }
  end

  def test_a_local_term_in_the_message_is_refused_on_publish_too
    configure
    make_record(title: 'The zzsecret total')
    sha = publisher.preview(7, 'alpha')['sha']
    terms('zzsecret')

    refuses(/message: contains 'zzsecret'/) { publisher.preview(7, 'alpha') }
    refuses(/message: contains 'zzsecret'/) { publisher.publish(7, 'alpha', sha) }
    assert_equal ['refs/heads/main'], origin_refs
  end

  def test_a_local_term_in_a_run_file_is_refused
    configure
    make_record
    terms('legacy.txt')
    runs = record['runs']
    update_record(runs: runs.merge('subject' => runs['subject'].merge('reason' => 'legacy.txt broke')))

    refuses(/repro-runs\/subject\.md: contains 'legacy\.txt'/) { publisher.preview(7, 'alpha') }
  end

  def test_an_issue_or_pr_reference_in_the_message_is_refused
    ['see #123', 'GH-45 broke', 'acme/shop#9'].each do |claim|
      configure
      FileUtils.rm_rf(File.join(@state.dir, 'repro'))
      make_record(claim:)

      refuses(/the message would link an issue or PR/) { publisher.preview(7, 'alpha') }
    end
  end

  def test_a_subject_that_is_not_on_origin_is_refused_naming_the_commit
    configure
    make_record
    sh('git', '-C', @root, 'push', '-q', '--force', 'origin', "#{@shas[0]}:refs/heads/main")
    sh('git', '-C', @root, 'fetch', '-q', 'origin')

    refuses(/not on origin \(first: #{@shas[1]}\); git fetch origin/) { publisher.preview(7, 'alpha') }
  end

  def test_a_failing_check_command_refuses_preview_and_publish_with_its_stderr
    flag = File.join(@tmp, 'fail')
    script = File.join(@tmp, 'check.rb')
    File.write(script, "if File.exist?(#{flag.dump})\n  warn 'message mentions a product'\n  exit 1\nend\n")
    configure('check_command' => [RbConfig.ruby, script])
    make_record
    sha = publisher.preview(7, 'alpha')['sha']
    FileUtils.touch(flag)

    refuses(/#{Regexp.escape(RbConfig.ruby)} refused: message mentions a product/) { publisher.preview(7, 'alpha') }
    refuses(/refused: message mentions a product/) { publisher.publish(7, 'alpha', sha) }
    assert_equal ['refs/heads/main'], origin_refs
  end

  def test_the_check_command_gets_the_message_file_and_every_published_file
    seen = File.join(@tmp, 'seen.json')
    script = File.join(@tmp, 'check.rb')
    File.write(script, "require 'json'\nFile.write(#{seen.dump}, JSON.generate('cwd' => Dir.pwd, 'files' => ARGV.to_h { [it, File.read(it)] }))\n")
    configure('check_command' => [RbConfig.ruby, script])
    make_record
    preview = publisher.preview(7, 'alpha')
    got = JSON.parse(File.read(seen))
    message, *files = got['files'].to_a

    assert_equal preview['message'], message.last
    assert_equal File.realpath(@root), File.realpath(got['cwd'])
    assert_equal preview['files'].map { it['path'] }, files.map { |path, _| path.split('/files/').last }
    assert_equal "want lib.txt=v1\n", files.first.last
  end

  def test_an_invalid_run_hint_or_check_command_is_refused
    configure('run_hints' => %w[svn])
    make_record
    refuses(/run_hints takes git or jj, not svn/) { publisher.preview(7, 'alpha') }
    configure('check_command' => [])
    refuses(/check_command must be a non-empty list/) { publisher.preview(7, 'alpha') }
  end

  def test_an_old_record_without_a_subject_is_refused
    configure
    make_record
    update_record(subject: nil)

    refuses(/no subject commit \(an old record\)/) { publisher.preview(7, 'alpha') }
  end

  def test_a_skipped_finding_has_nothing_to_publish
    configure
    rcommand('skip', KEY, 'alpha', '--reason', 'needs data')

    refuses(/the record has no subject commit/) { publisher.preview(7, 'alpha') }
  end

  def test_no_record_is_refused
    configure

    refuses(/no repro record for alpha on acme\/shop\/7/) { publisher.preview(7, 'alpha') }
  end

  def test_run_name_and_site_record_use_the_run_file_names
    pub = publisher

    assert_equal 'affected commit, code removed', pub.run_name('subject', removal: true)
    assert_equal 'affected commit', pub.run_name('subject', removal: false)
    configure
    make_record
    assert_equal %w[head parent subject], pub.site_record(record, repo_url: 'https://github.com/acme/shop')['run_files'].keys.sort
  end

  def test_construction_runs_nothing
    pub = Publisher.new('acme/shop', start: '/nonexistent', login: -> { flunk 'asked' })

    assert_kind_of Publisher, pub
  end

  def test_sync_defaults_to_the_core_publisher_and_an_extension_publisher_wins
    store = GenerateReviewArtifact::Store.new(meta: { 'pr' => { 'number' => 7, 'repo' => 'acme/shop' } }, findings: {})
    taken = -> { GenerateReviewArtifact::Sync.new(store, nil).instance_variable_get(:@publisher) }

    assert_kind_of Publisher, taken.call
    GenerateReviewArtifact::Registry.repro_publisher = :extension
    assert_equal :extension, taken.call
  ensure
    GenerateReviewArtifact::Registry.reset!
  end

  def removal_extra(from = 'old', to = 'gone') = ['--without-patch', patch_file('w.patch', removal_patch('legacy.txt', from, to))]

  def test_a_removal_record_publishes_the_removal_beneath_the_spec_commit
    configure
    make_record(spec: "want lib.txt=v2\n", extra: removal_extra)
    preview = publisher.preview(7, 'alpha')
    p0 = preview['removal']['sha']

    assert_equal %w[sha title commit_url], preview['removal'].keys
    assert_equal 'Remove the code under test', preview['removal']['title']
    assert_equal [p0], sh('git', '--git-dir', git_store, 'rev-list', '--parents', '-n', '1', preview['sha']).split.drop(1)
    assert_equal [@shas[1]], sh('git', '--git-dir', git_store, 'rev-list', '--parents', '-n', '1', p0).split.drop(1)
    assert_equal @shas[1], preview['parent']
    assert_equal "gone\n", cat(p0, 'legacy.txt')
    assert_equal "gone\n", cat(preview['sha'], 'legacy.txt')
    assert_equal ['fake_test.rb', 'legacy.txt', 'lib.txt'], tree_of(p0)
    assert_includes tree_of(preview['sha']), 'repro-runs/unchanged.md'
    assert_includes tree_of(preview['sha']), 'spec/alpha_spec.rb'
  end

  def test_the_removal_commit_message_has_no_repro_line_and_the_spec_commit_does
    configure('trailers' => ['Signed-off-by: Pat <pat@example.com>'])
    make_record(spec: "want lib.txt=v2\n", extra: removal_extra)
    preview = publisher.preview(7, 'alpha')

    assert_equal "Remove the code under test\n\nIt breaks when the total rounds.\n\n[skip ci]\nSigned-off-by: Pat <pat@example.com>", sh('git', '--git-dir', git_store, 'log', '-1', '--format=%B', preview['removal']['sha']).rstrip
    refute_includes cat(preview['removal']['sha']), 'Repro:'
    assert_includes cat(preview['sha']), "Repro: pr-7 alpha\nSigned-off-by: Pat <pat@example.com>"
    assert_match(/Passes without it/, preview['message'])
    assert_match(/Ran affected commit, code removed /, preview['message'])
  end

  def test_publishing_a_removal_pushes_both_commits_and_records_the_removal
    configure
    make_record(spec: "want lib.txt=v2\n", extra: removal_extra)
    preview = publisher.preview(7, 'alpha')
    publisher.publish(7, 'alpha', preview['sha'])

    assert_equal({ 'sha' => preview['removal']['sha'], 'title' => 'Remove the code under test' }, record['published'].first['removal'])
    assert_equal preview['removal']['sha'], sh('git', '--git-dir', @bare, 'rev-parse', "#{preview['sha']}^").strip
  end

  def test_a_without_patch_edited_since_the_run_is_refused
    configure
    make_record(spec: "want lib.txt=v2\n", extra: removal_extra)
    File.write(File.join(@state.dir, 'repro', 'alpha', 'without.patch'), removal_patch('legacy.txt', 'old', 'other'))

    refuses(/without patch changed since the run/) { publisher.preview(7, 'alpha') }
  end

  def test_a_without_patch_that_does_not_apply_is_refused
    configure
    make_record(spec: "want lib.txt=v2\n", extra: removal_extra)
    patch = removal_patch('legacy.txt', 'not there', 'gone')
    File.write(File.join(@state.dir, 'repro', 'alpha', 'without.patch'), patch)
    update_record(removal: record['removal'].merge('patch' => patch))

    refuses(/the without patch does not apply to #{@shas[1]}/) { publisher.preview(7, 'alpha') }
    assert_equal ['refs/heads/main'], origin_refs
  end

  def test_clean_deletes_exactly_the_branches_of_one_pull_request
    configure
    wanted = %w[alice/repro/42/a-1 alice/repro/42/b-c-2]
    keep = %w[alice/repro/420/a-1 alice/repro/4/a-1 alice/repro/42/x/y-1 alice/repro/42/plain bob/repro/42/a-1]
    (wanted + keep).each { sh('git', '-C', @root, 'push', '-q', 'origin', "#{@shas[0]}:refs/heads/#{it}") }

    assert_equal wanted.map { "refs/heads/#{it}" }.sort, publisher.clean(42, dry_run: true).sort
    assert_equal (wanted + keep).size + 1, origin_refs.size
    assert_equal wanted.map { "refs/heads/#{it}" }.sort, publisher.clean(42).sort
    assert_equal (keep.map { "refs/heads/#{it}" } + ['refs/heads/main']).sort, origin_refs.sort
    assert_empty publisher.clean(42)
  end

  def test_clean_through_the_command_lists_and_deletes
    configure
    sh('git', '-C', @root, 'push', '-q', 'origin', "#{@shas[0]}:refs/heads/alice/repro/7/alpha-1")
    link_review(@root)

    out = rcommand('clean', KEY, '--dry-run')
    assert_equal "would delete refs/heads/alice/repro/7/alpha-1\n", out
    assert_equal 0, @exit
    assert_includes origin_refs, 'refs/heads/alice/repro/7/alpha-1'
    assert_equal "deleted refs/heads/alice/repro/7/alpha-1\n", rcommand('clean', KEY)
    refute_includes origin_refs, 'refs/heads/alice/repro/7/alpha-1'
    assert_equal "no repro branches for #{KEY} on origin\n", rcommand('clean', KEY)
  end

  def test_clean_that_cannot_delete_exits_four
    configure
    sh('git', '-C', @root, 'push', '-q', 'origin', "#{@shas[0]}:refs/heads/alice/repro/7/alpha-1")
    File.write(File.join(@bare, 'hooks', 'pre-receive'), "#!/bin/sh\necho no >&2\nexit 1\n")
    File.chmod(0o755, File.join(@bare, 'hooks', 'pre-receive'))
    _out, err = capture_io { @exit = GenerateReviewArtifact::ReproCommand.run(['clean', KEY], site: FakeSite.new) }

    assert_equal 4, @exit
    assert_match(/deleting the repro branches of 7 failed/, err)
  end

  def test_published_lists_each_finding_with_branch_sha_and_time
    configure
    make_record
    publisher.publish(7, 'alpha', publisher.preview(7, 'alpha')['sha'])
    entry = record['published'].first

    assert_equal "alpha  alice/repro/7/alpha-1  #{entry['sha'][0, 10]}  #{entry['at']}\n", rcommand('published', KEY)
  end

  def test_title_is_stored_in_the_meta_and_limited_to_72_characters
    new_repro('alpha', extra: ['--title', '  A title  '])
    assert_equal 'A title', JSON.parse(File.read(File.join(@state.dir, 'repro', 'alpha', 'meta.json')))['title']
    rcommand('edit', KEY, 'alpha', '--claim-file', spec_file("c\n", 'c.txt'))
    assert_equal 'A title', JSON.parse(File.read(File.join(@state.dir, 'repro', 'alpha', 'meta.json')))['title']
    assert_raises(GenerateReviewArtifact::Commands::Refused) { rcommand('edit', KEY, 'alpha', '--title', 'x' * 73) }
    assert_raises(GenerateReviewArtifact::Commands::Refused) { rcommand('edit', KEY, 'alpha', '--title', ' ') }
  end

  def test_the_publish_keys_have_their_defaults
    config = GenerateReviewArtifact::RepoConfig.new('acme/shop', checkout: @root)

    assert_nil config.value('repro.publish.branch_prefix')
    assert_equal [], config.value('repro.publish.trailers')
    assert_equal true, config.value('repro.publish.skip_ci')
    assert_equal ['git'], config.value('repro.publish.run_hints')
    assert_nil config.value('repro.publish.check_command')
  end

  def record(id = 'alpha') = JSON.parse(File.read(File.join(@state.dir, 'repro', "#{id}.json")))
end

class ReproPublisherJjTest < Minitest::Test
  include PublisherHelpers

  def setup
    setup_publisher
    @root = make_jj_repo
    link_review(@root)
    @store = sh('jj', '-R', @root, 'git', 'root').strip
    sh('git', '--git-dir', @store, 'remote', 'add', 'origin', @bare)
    sh('git', '--git-dir', @store, 'push', '-q', 'origin', "#{@shas[2]}:refs/heads/main")
    sh('git', '--git-dir', @store, 'fetch', '-q', 'origin')
  end

  def teardown = teardown_publisher

  def git_store = @store

  def test_a_non_colocated_jj_repo_publishes_through_its_git_store
    configure
    new_repro('alpha', extra: ['--title', 'The total is off'])
    rcommand('run', KEY, 'alpha', '--on', @shas[1])
    working_copy = sh('jj', '-R', @root, '--color', 'never', 'diff', '--git', '-r', '@')
    preview = publisher.preview(7, 'alpha')
    publisher.publish(7, 'alpha', preview['sha'])

    assert_equal preview['sha'], sh('git', '--git-dir', @bare, 'rev-parse', 'refs/heads/alice/repro/7/alpha-1').strip
    assert_equal "want lib.txt=v1\n", cat(preview['sha'], 'spec/alpha_spec.rb')
    assert_equal working_copy, sh('jj', '-R', @root, '--color', 'never', 'diff', '--git', '-r', '@')
    assert_equal preview['sha'], JSON.parse(File.read(File.join(@state.dir, 'repro', 'alpha.json')))['published'].first['sha']
  end

  def test_a_jj_repo_whose_subject_is_not_on_origin_is_refused
    configure
    new_repro('alpha', extra: ['--title', 'The total is off'])
    rcommand('run', KEY, 'alpha', '--on', @shas[1])
    sh('git', '--git-dir', @store, 'update-ref', '-d', 'refs/remotes/origin/main')
    sh('git', '--git-dir', @store, 'push', '-q', 'origin', "#{@shas[0]}:refs/heads/main", '--force')
    sh('git', '--git-dir', @store, 'fetch', '-q', 'origin')

    refuses(/not on origin/) { publisher.preview(7, 'alpha') }
  end
end

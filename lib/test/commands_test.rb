require 'minitest/autorun'
require 'tmpdir'
require 'json'
require 'digest'
require_relative '../commands'
require_relative 'fake_github'
require_relative 'fake_site'
require_relative '../state'

class CommandsTest < Minitest::Test
  KEY = 'acme/shop/7'.freeze
  META = { 'pr' => { 'number' => 7, 'repo' => 'acme/shop', 'head_sha' => 'h1' } }.freeze
  FILE = "a\nb\ntarget\nc\n".freeze
  PATCH = "@@ -1,3 +1,4 @@\n a\n b\n+target\n c".freeze
  Commands = GenerateReviewArtifact::Commands

  def finding(**overrides)
    { 'id' => 'f1', 'source' => 'claude', 'file' => 'app.rb', 'line' => 3, 'line_text' => 'target', 'commit' => 'h1',
      'decision' => 'open', 'body' => 'claude text', 'claude_body' => 'claude text', 'label' => 'issue', 'subject' => 's' }.merge(overrides.transform_keys(&:to_s))
  end

  def github
    @github = FakeGitHub.new(texts: { 'app.rb' => FILE }, patches: { 'app.rb' => PATCH })
    ->(_repo) { @github }
  end

  def seeded_site(**finding_overrides)
    FakeSite.new.tap do |site|
      site.put_page(KEY, {})
      site.touch(KEY, 'review/meta', META)
      site.touch(KEY, 'findings/f1', finding(**finding_overrides))
    end
  end

  def build_dir(dir)
    FileUtils.mkdir_p(File.join(dir, 'build'))
    File.write(File.join(dir, 'build', 'index.html'), '<html></html>')
    File.write(File.join(dir, 'build', 'review-data.json'), JSON.generate(META))
    Commands.write_docs(File.join(dir, 'build'), { 'review/meta' => META, 'findings/f1' => finding })
  end

  def test_publish_refuses_when_the_page_exists
    site = seeded_site
    Dir.mktmpdir do |dir|
      build_dir(dir)
      error = assert_raises(Commands::Refused) { Commands.publish(site, dir, github:) }

      assert_match(/page exists/, error.message)
      assert_empty site.writes
      refute File.exist?(File.join(dir, 'url'))
    end
  end

  def test_a_first_sync_that_fails_leaves_the_page_and_says_how_to_finish
    site = FakeSite.new
    failing = ->(_repo) { raise GenerateReviewArtifact::GitHubError, 'gh api: not logged in' }
    Dir.mktmpdir do |dir|
      build_dir(dir)
      error = assert_raises(GenerateReviewArtifact::GitHubError) { Commands.publish(site, dir, github: failing) }

      assert_includes error.message, 'not logged in'
      assert_includes error.message, "sync --key #{KEY} --apply private"
      assert_equal 'https://pages.fake/r/acme/shop/7/', File.read(File.join(dir, 'url'))
      assert site.page?(KEY)
    end
  end

  def test_publish_seeds_create_only_and_writes_the_url
    site = FakeSite.new
    Dir.mktmpdir do |dir|
      build_dir(dir)
      out, = capture_io { Commands.publish(site, dir, github:) }

      assert_equal 'https://pages.fake/r/acme/shop/7/', File.read(File.join(dir, 'url'))
      assert_equal "https://pages.fake/r/acme/shop/7/\n", out.lines.last
      assert_equal %w[create], site.writes.first.map { it['op'] }.uniq
      assert_equal 2, site.writes.first.size
      assert_equal 'claude text', site.doc(KEY, 'findings', 'f1')['data']['body']
      assert_equal 1, site.doc(KEY, 'review', 'meta')['version']
      assert site.doc(KEY, 'github', 'snapshot')
    end
  end

  def test_publish_stamps_repro_publish_on_the_meta_only_when_a_publisher_is_configured
    [true, false].each do |stamped|
      configured = stamped
      site = FakeSite.new
      Dir.mktmpdir do |dir|
        build_dir(dir)
        capture_io { Commands.publish(site, dir, github:, repro_publish: configured) }

        stamped ? assert_equal(true, site.doc(KEY, 'review', 'meta')['data']['repro_publish']) : assert_nil(site.doc(KEY, 'review', 'meta')['data']['repro_publish'])
      end
    end
  end

  def test_replace_keeps_the_stamp_on_the_meta
    site = seeded_site
    Dir.mktmpdir do |dir|
      replace_dir(dir)
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false, repro_publish: true) }

      assert_equal true, site.doc(KEY, 'review', 'meta')['data']['repro_publish']
    end
  end

  def test_replace_keeps_a_reply_with_its_finalized_fields
    site = seeded_site
    mine = { 'thread' => 'f1', 'reply_body' => 'mine', 'reply_decision' => 'approved', 'reply_finalized' => true, 'reply_finalized_at' => 't0' }
    site.touch(KEY, 'assess/r2-1', mine)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'build'))
      File.write(File.join(dir, 'build', 'index.html'), '<html>new</html>')
      File.write(File.join(dir, 'build', 'review-data.json'), JSON.generate(META))
      Commands.write_docs(File.join(dir, 'build'), { 'review/meta' => META, 'findings/f1' => finding, 'assess/r2-1' => { 'thread' => 'f1', 'reply_body' => 'rebuilt' } })
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }
    end

    assert_equal mine, site.doc(KEY, 'assess', 'r2-1')['data']
  end

  def test_publish_stamps_repro_on_the_meta_from_the_eager_setting
    [true, false].each do |eager|
      site = FakeSite.new
      site.stored_settings = site.stored_settings.merge('repro_eager' => eager)
      Dir.mktmpdir do |dir|
        build_dir(dir)
        capture_io { Commands.publish(site, dir, github:) }

        assert_equal eager, site.doc(KEY, 'review', 'meta')['data']['repro']
      end
    end
  end

  def test_publish_with_a_site_that_cannot_be_asked_creates_nothing
    site = FakeSite.new
    site.settings_down = true
    Dir.mktmpdir do |dir|
      build_dir(dir)

      assert_raises(GenerateReviewArtifact::Site::Unreachable) { Commands.publish(site, dir, github:) }
      refute site.page?(KEY)
      assert_empty site.writes
    end
  end

  def test_replace_keeps_the_repro_the_page_was_published_with
    [[{ 'repro' => true }, true], [{}, nil]].each do |current, kept|
      site = FakeSite.new
      site.put_page(KEY, {})
      site.touch(KEY, 'review/meta', META.merge(current))
      site.stored_settings = site.stored_settings.merge('repro_eager' => !kept)
      Dir.mktmpdir do |dir|
        replace_dir(dir)
        capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }

        kept.nil? ? refute_includes(site.doc(KEY, 'review', 'meta')['data'], 'repro') : assert_equal(kept, site.doc(KEY, 'review', 'meta')['data']['repro'])
        assert_equal 'new', site.doc(KEY, 'review', 'meta')['data']['built_at']
      end
    end
  end

  def test_settings_get_prints_every_setting_or_one_value
    site = FakeSite.new

    assert_equal "repro_on_request: yes\nrepro_attempts: 2\nrepro_eager: no", Commands.settings(site, 'get')
    assert_equal 'no', Commands.settings(site, 'get', 'repro_eager')
    assert_equal '2', Commands.settings(site, 'get', 'repro_attempts')
    assert_raises(Commands::Refused) { Commands.settings(site, 'get', 'nope') }
  end

  def test_settings_set_changes_one_key_by_the_type_it_already_has
    site = FakeSite.new
    Commands.settings(site, 'set', 'repro_eager', 'yes')
    Commands.settings(site, 'set', 'repro_attempts', '4')

    assert_equal({ 'repro_on_request' => true, 'repro_attempts' => 4, 'repro_eager' => true }, site.settings)
  end

  def test_settings_set_changes_the_watch_and_dispatch_keys
    site = FakeSite.new
    site.stored_settings = site.stored_settings.merge('watch_on' => true, 'dispatch_on' => false, 'dispatch_rounds' => false)
    Commands.settings(site, 'set', 'dispatch_on', 'yes')
    Commands.settings(site, 'set', 'watch_on', 'no')

    assert_equal 'yes', Commands.settings(site, 'get', 'dispatch_on')
    assert_equal 'no', Commands.settings(site, 'get', 'watch_on')
    assert_equal 'no', Commands.settings(site, 'get', 'dispatch_rounds')
  end

  def test_settings_set_changes_a_daily_cap_as_a_number
    site = FakeSite.new
    site.stored_settings = site.stored_settings.merge('dispatch_reviews_per_day' => 5)
    Commands.settings(site, 'set', 'dispatch_reviews_per_day', '0')

    assert_equal '0', Commands.settings(site, 'get', 'dispatch_reviews_per_day')
    assert_equal 0, site.settings['dispatch_reviews_per_day']
  end

  def test_settings_set_refuses_what_it_cannot_read
    site = FakeSite.new
    [%w[nope yes], %w[repro_eager maybe], %w[repro_attempts two]].each do |key, value|
      assert_raises(Commands::Refused) { Commands.settings(site, 'set', key, value) }
    end
    assert_equal false, site.settings['repro_eager']
  end

  def test_settings_with_a_site_that_cannot_be_asked_does_not_answer_with_a_default
    site = FakeSite.new
    site.settings_down = true

    assert_raises(GenerateReviewArtifact::Site::Unreachable) { Commands.settings(site, 'get') }
    assert_raises(GenerateReviewArtifact::Site::Unreachable) { Commands.settings(site, 'set', 'repro_eager', 'yes') }
  end

  def replace_dir(dir, meta: META.merge('built_at' => 'new'))
    FileUtils.mkdir_p(File.join(dir, 'build'))
    File.write(File.join(dir, 'build', 'index.html'), '<html>new</html>')
    File.write(File.join(dir, 'build', 'review-data.json'), JSON.generate(META))
    Commands.write_docs(File.join(dir, 'build'), { 'review/meta' => meta, 'findings/f1' => finding, 'findings/f2' => finding.merge('id' => 'f2') })
  end

  def with_state_home
    Dir.mktmpdir do |home|
      saved = ENV['XDG_STATE_HOME']
      ENV['XDG_STATE_HOME'] = home
      yield
    ensure
      saved ? ENV['XDG_STATE_HOME'] = saved : ENV.delete('XDG_STATE_HOME')
    end
  end

  def build_out(dir, head:)
    File.write(File.join(dir, 'index.html'), '<html>new</html>')
    File.write(File.join(dir, 'review-data.json'), JSON.generate(META.merge('head' => { 'sha' => head })))
    Commands.write_docs(dir, { 'review/meta' => META, 'findings/f1' => finding })
  end

  def test_publish_takes_the_directory_build_out_wrote
    with_state_home do
      site = FakeSite.new
      Dir.mktmpdir do |out|
        build_out(out, head: 'h1')
        capture_io { Commands.publish(site, out, github:, sync: false) }
      end

      assert site.page?(KEY)
      assert_equal 'claude text', site.doc(KEY, 'findings', 'f1')['data']['body']
    end
  end

  def test_replace_from_another_directory_refreshes_the_state_build_so_status_reports_the_new_head
    with_state_home do
      state = GenerateReviewArtifact::State.new(KEY)
      FileUtils.mkdir_p(File.join(state.dir, 'build'))
      File.write(File.join(state.dir, 'build', 'review-data.json'), JSON.generate(META.merge('head' => { 'sha' => 'old' })))
      site = seeded_site
      Dir.mktmpdir do |out|
        build_out(out, head: 'new')
        out_text, = capture_io { Commands.publish(site, out, github:, replace: true, sync: false) }

        assert_equal 'new', state.built_head
        assert_equal '<html>new</html>', File.read(File.join(state.dir, 'build', 'index.html'))
        assert_equal "#{site.page_base}/r/#{KEY}/", File.read(File.join(state.dir, 'url'))
        assert_match %r{/r/#{KEY}/}, out_text
      end
    end
  end

  def test_replace_refuses_without_a_page
    site = FakeSite.new
    Dir.mktmpdir do |dir|
      replace_dir(dir)
      error = assert_raises(Commands::Refused) { Commands.publish(site, dir, github:, replace: true) }

      assert_equal 'no page to replace', error.message
      assert_empty site.writes
    end
  end

  def test_replace_without_sync_only_sets_meta_and_creates_missing_docs
    site = seeded_site
    site.touch(KEY, 'findings/f1', finding.merge('subject' => 'her edit'))
    site.touch(KEY, 'threads/t1', { 'id' => 't1' })
    Dir.mktmpdir do |dir|
      replace_dir(dir)
      out, = capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }

      assert_equal "https://pages.fake/r/acme/shop/7/\n", out
      assert_equal '<html>new</html>', site.pages[KEY]['index.html']
      assert_equal 'new', site.doc(KEY, 'review', 'meta')['data']['built_at']
      assert_equal 2, site.doc(KEY, 'review', 'meta')['version']
      assert_equal 'her edit', site.doc(KEY, 'findings', 'f1')['data']['subject']
      assert_equal 2, site.doc(KEY, 'findings', 'f1')['version']
      assert_equal 1, site.doc(KEY, 'threads', 't1')['version']
      assert_equal 1, site.doc(KEY, 'findings', 'f2')['version']
      sets = site.writes.flatten.select { it['op'] == 'set' }
      assert_equal [%w[review meta]], sets.map { [it['collection'], it['id']] }
      assert_equal 1, sets.first['if_version']
      assert_equal %w[findings/f2], site.writes.flatten.select { it['op'] == 'create' }.map { "#{it['collection']}/#{it['id']}" }
      assert File.exist?(File.join(dir, 'url'))
    end
  end

  def test_replace_keeps_the_body_the_reviewer_wrote_on_an_existing_finding
    site = seeded_site('body' => 'my own words', 'claude_body' => nil)
    Dir.mktmpdir do |dir|
      replace_dir(dir)
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }

      assert_equal ['my own words', nil], site.doc(KEY, 'findings', 'f1')['data'].values_at('body', 'claude_body')
      assert_equal 'claude text', site.doc(KEY, 'findings', 'f2')['data']['body']
    end
  end

  def dismissed_site(**overrides)
    seeded_site(decision: 'dropped', dropped_at: '2026-11-26T10:00:00Z', subject: 'Missing nil check', **overrides)
  end

  def raised_dir(dir, *raised)
    FileUtils.mkdir_p(File.join(dir, 'build'))
    File.write(File.join(dir, 'build', 'index.html'), '<html>new</html>')
    File.write(File.join(dir, 'build', 'review-data.json'), JSON.generate(META))
    docs = raised.to_h { ["findings/#{it['id']}", it] }
    Commands.write_docs(File.join(dir, 'build'), { 'review/meta' => META.merge('built_at' => 'new') }.merge(docs))
  end

  def test_replace_refuses_a_finding_that_reuses_the_id_of_a_different_one_and_changes_nothing
    site = seeded_site(fingerprint: 'aaaa', subject: 'Missing nil check')
    Dir.mktmpdir do |dir|
      raised_dir(dir, finding(id: 'f1', fingerprint: 'bbbb', subject: 'Unused argument'))
      error = assert_raises(Commands::Refused) { Commands.publish(site, dir, github:, replace: true, sync: false) }

      assert_includes error.message, 'f1'
      assert_includes error.message, 'Missing nil check'
      assert_includes error.message, 'Unused argument'
      assert_equal 'Missing nil check', site.doc(KEY, 'findings', 'f1')['data']['subject']
      assert_nil site.pages[KEY]['index.html']
      assert_empty site.writes
    end
  end

  def test_replace_keeps_a_finding_whose_subject_the_reviewer_edited
    site = seeded_site(fingerprint: 'aaaa', subject: 'her edit')
    Dir.mktmpdir do |dir|
      raised_dir(dir, finding(id: 'f1', fingerprint: 'aaaa', subject: 'Missing nil check'))
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }

      assert_equal 'her edit', site.doc(KEY, 'findings', 'f1')['data']['subject']
    end
  end

  def test_replace_does_not_check_a_finding_published_before_fingerprints
    site = seeded_site(subject: 'Missing nil check')
    Dir.mktmpdir do |dir|
      raised_dir(dir, finding(id: 'f1', fingerprint: 'bbbb', subject: 'Unused argument'))
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }

      assert_equal 'Missing nil check', site.doc(KEY, 'findings', 'f1')['data']['subject']
    end
  end

  def test_replace_does_not_bring_back_a_finding_the_reviewer_dismissed
    site = dismissed_site
    Dir.mktmpdir do |dir|
      raised_dir(dir, finding(id: 'r1-f1', subject: 'missing nil check.'), finding(id: 'r1-f2', subject: 'Unrelated problem'))
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }

      assert_nil site.doc(KEY, 'findings', 'r1-f1')
      assert_equal 'Unrelated problem', site.doc(KEY, 'findings', 'r1-f2')['data']['subject']
    end
  end

  def test_replace_brings_back_a_finding_on_another_file_with_the_dismissed_subject
    site = dismissed_site
    Dir.mktmpdir do |dir|
      raised_dir(dir, finding(id: 'r1-f1', file: 'other.rb', subject: 'Missing nil check'))
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }

      assert_equal 'open', site.doc(KEY, 'findings', 'r1-f1')['data']['decision']
    end
  end

  def test_replace_brings_back_a_finding_whose_dismissal_ended_with_a_comment_deleted_on_github
    site = dismissed_site(deleted_on_github_at: '2026-11-27T09:00:00Z')
    Dir.mktmpdir do |dir|
      raised_dir(dir, finding(id: 'r1-f1', subject: 'Missing nil check'))
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }

      assert_equal 'open', site.doc(KEY, 'findings', 'r1-f1')['data']['decision']
    end
  end

  def test_page_only_swaps_the_page_code_and_keeps_the_live_data_and_docs
    site = seeded_site
    live = JSON.generate(META.merge('built_at' => 'live'))
    site.put_page(KEY, { 'index.html' => '<html>old</html>', 'review-data.json' => live }, replace: true)
    out, = capture_io { Commands.publish_page(site, KEY) }

    assert_equal "https://pages.fake/r/acme/shop/7/\n", out
    assert_equal JSON.parse(live).merge('relations' => [], 'relations_source' => { 'source' => 'none', 'reason' => 'review-page relations was not run for this review' }), JSON.parse(site.pages[KEY]['review-data.json'])
    assert_includes site.pages[KEY]['index.html'], '<title>PR #7 Review</title>'
    assert_empty site.writes
  end

  def test_page_only_regenerates_the_relations_and_keeps_every_other_key
    cached = { 'version' => 2, 'source' => 'xref', 'head_sha' => 'h1', 'merge_base' => 'm1', 'built_at' => 't', 'plugins' => [], 'walk_errors' => 0, 'edges' => [] }
    stored = META.merge('pr' => META['pr'].merge('merge_base' => 'm1'),
      'built_at' => 'live', 'relations' => ['stale'],
      'head' => { 'sha' => 'h1', 'files' => [
        { 'path' => 'app/models/a_thing.rb', 'status' => 'added', 'patch' => '', 'blob' => 'k1' },
        { 'path' => 'app/models/b_thing.rb', 'status' => 'added', 'patch' => '', 'blob' => 'k2' }
      ] },
      'blobs' => { 'k1' => "class AThing\nend\n", 'k2' => "class BThing\n  AThing\nend\n" }
    )
    site = FakeSite.new
    site.put_page(KEY, { 'index.html' => '<html>old</html>', 'review-data.json' => JSON.generate(stored) }, replace: true)
    with_state_home do
      state = GenerateReviewArtifact::State.new(KEY)
      FileUtils.mkdir_p(state.dir)
      File.write(File.join(state.dir, 'relations.json'), JSON.generate(cached))
      capture_io { Commands.publish_page(site, KEY) }
    end
    put = JSON.parse(site.pages[KEY]['review-data.json'])

    assert_equal [[%w[app/models/b_thing.rb app/models/a_thing.rb constant], false, 'regex']], put['relations'].map { [[it['from']['path'], it['to']['path'], it['kind']], it['sure'], it['basis']] }
    assert_equal stored.except('relations'), put.except('relations', 'relations_source')
    assert_equal 'xref', put['relations_source']['source']
  end

  def test_page_only_keeps_the_stored_xref_edges_without_the_state_dir
    source = { 'source' => 'xref', 'head_sha' => 'h1', 'built_at' => 't', 'plugins' => [], 'walk_errors' => 0 }
    stored = META.merge('built_at' => 'live', 'relations' => ['kept'], 'relations_source' => source)
    site = FakeSite.new
    site.put_page(KEY, { 'index.html' => '<html>old</html>', 'review-data.json' => JSON.generate(stored) }, replace: true)
    with_state_home { capture_io { Commands.publish_page(site, KEY) } }
    put = JSON.parse(site.pages[KEY]['review-data.json'])

    assert_equal [['kept'], source], put.values_at('relations', 'relations_source')
  end

  def test_page_only_takes_the_edges_from_a_matching_relations_file
    edge = { 'from' => { 'path' => 'x.rb', 'line' => 1 }, 'to' => { 'path' => 'y.rb', 'line' => 1 }, 'kind' => 'constant', 'why' => 'Y', 'sure' => true, 'count' => 1 }
    stored = { 'pr' => META['pr'].merge('merge_base' => 'm1'), 'built_at' => 'live' }
    site = FakeSite.new
    site.put_page(KEY, { 'index.html' => '<html>old</html>', 'review-data.json' => JSON.generate(stored) }, replace: true)
    with_state_home do
      state = GenerateReviewArtifact::State.new(KEY)
      FileUtils.mkdir_p(state.dir)
      File.write(File.join(state.dir, 'relations.json'), JSON.generate('version' => 2, 'source' => 'xref', 'head_sha' => 'h1', 'merge_base' => 'm1', 'built_at' => 't', 'plugins' => ['p'], 'walk_errors' => 1, 'edges' => [edge]))
      capture_io { Commands.publish_page(site, KEY) }
    end
    put = JSON.parse(site.pages[KEY]['review-data.json'])

    assert_equal [[edge], 'xref', 1], [put['relations'], put['relations_source']['source'], put['relations_source']['walk_errors']]
  end

  OUTSIDE = { 'src/x.rb' => 'rel-0123456789abcdef.txt', 'src/y.rb' => 'rel-fedcba9876543210.txt' }.freeze

  def outside_data = META.merge('relations_source' => { 'source' => 'xref', 'outside' => OUTSIDE })

  def test_publish_sends_the_outside_files_that_exist_and_drops_the_names_that_do_not
    site = FakeSite.new
    Dir.mktmpdir do |dir|
      build_dir(dir)
      File.write(File.join(dir, 'build', 'review-data.json'), JSON.generate(outside_data))
      FileUtils.mkdir_p(File.join(dir, 'related-files'))
      File.write(File.join(dir, 'related-files', 'rel-0123456789abcdef.txt'), "class X\nend\n")
      capture_io { Commands.publish(site, dir, github:) }

      assert_equal "class X\nend\n", site.pages[KEY]['rel-0123456789abcdef.txt']
      refute site.pages[KEY].key?('rel-fedcba9876543210.txt')
      assert_equal({ 'src/x.rb' => 'rel-0123456789abcdef.txt' }, JSON.parse(site.pages[KEY]['review-data.json']).dig('relations_source', 'outside'))
    end
  end

  def test_page_only_sends_the_outside_files_and_drops_the_names_that_do_not_exist
    stored = outside_data.merge('built_at' => 'live')
    site = FakeSite.new
    site.put_page(KEY, { 'index.html' => '<html>old</html>', 'review-data.json' => JSON.generate(stored), 'rel-gone.txt' => 'x' }, replace: true)
    with_state_home do
      state = GenerateReviewArtifact::State.new(KEY)
      FileUtils.mkdir_p(File.join(state.dir, 'related-files'))
      File.write(File.join(state.dir, 'related-files', 'rel-fedcba9876543210.txt'), 'class Y; end')
      capture_io { Commands.publish_page(site, KEY) }
    end

    assert_equal ['index.html', 'rel-fedcba9876543210.txt', 'review-data.json', shiki_name], site.pages[KEY].keys.sort
    assert_equal 'class Y; end', site.pages[KEY]['rel-fedcba9876543210.txt']
    assert_equal({ 'src/y.rb' => 'rel-fedcba9876543210.txt' }, JSON.parse(site.pages[KEY]['review-data.json']).dig('relations_source', 'outside'))
  end

  def test_page_only_refuses_without_the_live_review_data
    site = FakeSite.new
    error = assert_raises(Commands::Refused) { Commands.publish_page(site, KEY) }

    assert_equal "no review-data.json on #{KEY}; publish the page first", error.message
    refute site.page?(KEY)
  end

  def test_replace_with_sync_syncs_once_and_a_second_sync_only_refreshes_the_snapshot
    site = seeded_site
    Dir.mktmpdir do |dir|
      replace_dir(dir)
      capture_io { Commands.publish(site, dir, github:, replace: true) }
      before = site.writes.size
      capture_io { Commands.site_sync(site, KEY, github:) }

      assert_equal before + 1, site.writes.size
      assert_equal %w[github/snapshot], site.writes.last.map { "#{it['collection']}/#{it['id']}" }
    end
  end

  OLD = %w[a1 b2 c3 d4 e5 f6 07].to_h { [it, it * 20] }.freeze

  def old_commit(name) = { 'sha' => OLD[name], 'title' => "old #{name}", 'files' => [{ 'path' => 'app.rb', 'blob' => "blob-#{name}" }] }

  def rewritten_dir(dir)
    data = META.merge(
      'commits' => [{ 'sha' => 'h1' * 20, 'title' => 'now', 'files' => [{ 'path' => 'app.rb', 'blob' => 'blob-now' }] }],
      'head' => { 'sha' => 'h1' * 20, 'files' => [{ 'path' => 'app.rb', 'blob' => 'blob-head', 'base_blob' => 'base:app.rb' }] },
      'blobs' => { 'blob-now' => 'n', 'blob-head' => 'h', 'base:app.rb' => 'b', **OLD.keys.to_h { ["blob-#{it}", it] } },
      'rewritten_commits' => OLD.keys.map { old_commit(it) }
    )
    meta = META.merge('built_at' => 'new', 'rewritten_commits' => OLD.keys.map { old_commit(it).slice('sha', 'title') })
    FileUtils.mkdir_p(File.join(dir, 'build'))
    File.write(File.join(dir, 'build', 'index.html'), '<html>new</html>')
    File.write(File.join(dir, 'build', 'review-data.json'), JSON.generate(data))
    Commands.write_docs(File.join(dir, 'build'), { 'review/meta' => meta, 'findings/f9' => finding('id' => 'f9', 'commit' => OLD['f6']) })
  end

  def test_replace_carries_only_the_rewritten_commits_the_page_still_refers_to
    site = seeded_site('commit' => OLD['a1'], 'decision' => 'dropped')
    site.touch(KEY, 'findings/gh-1', finding('id' => 'gh-1', 'source' => 'github', 'finalized' => true, 'commit' => OLD['b2']))
    site.touch(KEY, 'threads/t1', { 'anchor' => { 'kind' => 'line', 'commit' => OLD['c3'], 'path' => 'app.rb', 'end' => 3 } })
    site.touch(KEY, 'repro/f1', { 'runs' => { 'subject' => { 'commit' => OLD['d4'] } } })
    site.touch(KEY, 'assess/r1-f1', { 'evidence' => "app.rb:3 at #{OLD['e5'][0, 10]} still returns nil" })
    site.touch(KEY, 'review/meta', META.merge('rewritten_commits' => [{ 'sha' => OLD['07'] }]))
    Dir.mktmpdir do |dir|
      rewritten_dir(dir)
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }

      kept = %w[a1 b2 c3 d4 e5 f6].map { OLD[it] }
      published = JSON.parse(site.pages[KEY]['review-data.json'])
      assert_equal kept, published['rewritten_commits'].map { it['sha'] }
      assert_equal %w[base:app.rb blob-a1 blob-b2 blob-c3 blob-d4 blob-e5 blob-f6 blob-head blob-now], published['blobs'].keys.sort
      assert_equal published, JSON.parse(File.read(File.join(dir, 'build', 'review-data.json')))
      assert_equal kept, site.doc(KEY, 'review', 'meta')['data']['rewritten_commits'].map { it['sha'] }
    end
  end

  def test_replace_drops_every_rewritten_commit_once_nothing_refers_to_them
    site = seeded_site('commit' => 'h1' * 20)
    Dir.mktmpdir do |dir|
      rewritten_dir(dir)
      Commands.write_docs(File.join(dir, 'build'), { 'review/meta' => META.merge('rewritten_commits' => []) })
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }

      published = JSON.parse(site.pages[KEY]['review-data.json'])
      assert_empty published['rewritten_commits']
      assert_equal %w[base:app.rb blob-head blob-now], published['blobs'].keys.sort
    end
  end

  def test_replace_retries_a_meta_version_conflict
    site = seeded_site
    site.before_write = -> { site.touch(KEY, 'review/meta', META) }
    Dir.mktmpdir do |dir|
      replace_dir(dir)
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }

      metas = site.writes.select { |ops| ops.any? { it['op'] == 'set' } }
      assert_equal [1, 2], metas.map { it.first['if_version'] }
      assert_equal 3, site.doc(KEY, 'review', 'meta')['version']
    end
  end

  def test_replace_gives_up_after_three_meta_conflicts
    site = seeded_site
    site.define_singleton_method(:write) { |_key, _ops| raise GenerateReviewArtifact::Site::Error.new('version_conflict', 'x', current: 9) }
    Dir.mktmpdir do |dir|
      replace_dir(dir)
      assert_raises(Commands::Refused) { Commands.publish(site, dir, github:, replace: true, sync: false) }
    end
  end

  LEGACY = { 'commit' => 'c1', 'line' => 62, 'line_text' => 'this.pause();' }.freeze
  FRESH = { 'commit' => 'c1', 'line' => 61, 'line_text' => 'meant', 'line_basis' => 'commit' }.freeze

  def repair(existing: {}, gh: nil, fresh: FRESH)
    site = seeded_site(**LEGACY, **existing)
    site.touch(KEY, 'gh/f1', gh) if gh
    out = nil
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'build'))
      File.write(File.join(dir, 'build', 'index.html'), '<html>new</html>')
      File.write(File.join(dir, 'build', 'review-data.json'), JSON.generate(META))
      Commands.write_docs(File.join(dir, 'build'), { 'review/meta' => META.merge('built_at' => 'new'), 'findings/f1' => finding.merge(fresh) })
      out, = capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }
    end
    [site, out]
  end

  def test_replace_re_anchors_a_legacy_finding_from_the_build
    site, out = repair
    stored = site.doc(KEY, 'findings', 'f1')

    assert_equal [61, 'meant', 'commit'], stored['data'].values_at('line', 'line_text', 'line_basis')
    assert_equal 2, stored['version']
    assert_equal "f1: re-anchored app.rb:62 → 61 @c1\nhttps://pages.fake/r/acme/shop/7/\n", out
    assert_equal [{ 'op' => 'update', 'collection' => 'findings', 'id' => 'f1', 'data' => { 'line' => 61, 'line_text' => 'meant', 'line_basis' => 'commit' }, 'if_version' => 1 }],
                 site.writes.flatten.select { it['op'] == 'update' }
  end

  def test_replace_only_stamps_a_legacy_finding_whose_line_was_right
    site, out = repair(existing: { 'line' => 61, 'line_text' => 'meant' })

    assert_equal 'commit', site.doc(KEY, 'findings', 'f1')['data']['line_basis']
    assert_equal "https://pages.fake/r/acme/shop/7/\n", out
  end

  def test_replace_leaves_alone_a_finding_that_is_already_on_the_commit_basis
    site, = repair(existing: { 'line_basis' => 'commit', 'line' => 61, 'line_text' => 'meant' })

    assert_equal 1, site.doc(KEY, 'findings', 'f1')['version']
  end

  def test_replace_does_not_repair_what_the_reviewer_or_github_owns
    { 'dropped' => { existing: { 'decision' => 'dropped' } },
      'finalized' => { existing: { 'finalized' => true } },
      'github' => { existing: { 'source' => 'github' } },
      'edited line' => { existing: { 'line_set' => true } },
      'pending' => { gh: { 'state' => 'pending' } },
      'posted' => { gh: { 'state' => 'posted' } },
      'other commit' => { existing: { 'commit' => 'c9' } },
      'rewritten build' => { fresh: { 'line_basis' => nil } } }.each do |name, options|
      site, out = repair(**options)

      assert_equal 1, site.doc(KEY, 'findings', 'f1')['version'], name
      assert_equal 62, site.doc(KEY, 'findings', 'f1')['data']['line'], name
      refute_includes out, 're-anchored', name
    end
  end

  CANDIDATE = { 'commit' => nil, 'line' => 62, 'line_text' => nil, 'decision' => 'dropped' }.freeze
  FRESH_CANDIDATE = { 'commit' => nil, 'line' => 62, 'line_text' => 'this.pause();', 'line_basis' => 'head', 'decision' => 'dropped' }.freeze

  def test_replace_gives_a_published_candidate_its_head_line_text
    %w[dropped approved].each do |decision|
      site, out = repair(existing: CANDIDATE.merge('decision' => decision), fresh: FRESH_CANDIDATE)
      stored = site.doc(KEY, 'findings', 'f1')['data']

      assert_equal ['this.pause();', 'head', decision], stored.values_at('line_text', 'line_basis', 'decision'), decision
      assert_equal "f1: took the text of app.rb:62 from the PR head\nhttps://pages.fake/r/acme/shop/7/\n", out, decision
    end
  end

  def test_replace_leaves_a_candidate_alone_when_the_build_has_another_one_at_its_id
    site, out = repair(existing: CANDIDATE, fresh: FRESH_CANDIDATE.merge('line' => 9))

    assert_equal 1, site.doc(KEY, 'findings', 'f1')['version']
    assert_equal "https://pages.fake/r/acme/shop/7/\n", out
  end

  def test_replace_retries_a_repair_that_hit_a_version_conflict
    site = seeded_site(**LEGACY)
    site.before_write = -> { site.touch(KEY, 'findings/f1', finding(**LEGACY)) }
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'build'))
      File.write(File.join(dir, 'build', 'index.html'), '<html>new</html>')
      File.write(File.join(dir, 'build', 'review-data.json'), JSON.generate(META))
      Commands.write_docs(File.join(dir, 'build'), { 'review/meta' => META, 'findings/f1' => finding.merge(FRESH) })
      capture_io { Commands.publish(site, dir, github:, replace: true, sync: false) }
    end

    assert_equal [61, 3], site.doc(KEY, 'findings', 'f1').then { [it['data']['line'], it['version']] }
  end

  def test_sync_writes_pinned_sets
    site = seeded_site
    capture_io { Commands.site_sync(site, KEY, github:) }

    ops = site.writes.last
    assert_equal ['set'], ops.map { it['op'] }.uniq
    assert_equal({ 'github/snapshot' => 0, 'pushes/log' => 0 }, ops.to_h { ["#{it['collection']}/#{it['id']}", it['if_version']] })
  end

  def test_sync_retries_when_a_doc_changed_meanwhile
    site = seeded_site(decision: 'open')
    comment = { 'id' => 'N1', 'databaseId' => 1, 'path' => 'app.rb', 'line' => 3, 'body' => 'my text', 'review' => 'R1',
                'state' => 'PENDING', 'author' => 'viewer', 'commit' => 'h1' }
    gh = FakeGitHub.new(comments: [comment], texts: { 'app.rb' => FILE }, patches: { 'app.rb' => PATCH })
    site.before_write = -> { site.touch(KEY, 'findings/f1', finding(subject: 'edited meanwhile')) }
    capture_io { Commands.site_sync(site, KEY, github: ->(_) { gh }) }

    assert_equal 2, site.writes.size
    assert_equal 1, site.writes.first.find { it['collection'] == 'findings' }['if_version']
    assert_equal 2, site.writes.last.find { it['collection'] == 'findings' }['if_version']
    assert_equal 'approved', site.doc(KEY, 'findings', 'f1')['data']['decision']
    assert_equal 'edited meanwhile', site.doc(KEY, 'findings', 'f1')['data']['subject']
  end

  def test_sync_gives_up_after_three_conflicts
    site = seeded_site
    site.define_singleton_method(:write) { |key, ops| raise GenerateReviewArtifact::Site::Error.new('version_conflict', 'x', current: 9) }
    assert_raises(Commands::Refused) { capture_io { Commands.site_sync(site, KEY, github:) } }
  end

  def test_sync_with_apply_does_not_rerun_after_github_changed
    site = seeded_site(decision: 'approved')
    gh = github.call(nil)
    site.before_write = -> { site.touch(KEY, 'gh/f1', {}) }
    error = assert_raises(Commands::Refused) { capture_io { Commands.site_sync(site, KEY, github: ->(_) { gh }, apply: 'private') } }

    assert_match(/not re-running/, error.message)
    assert_equal %w[addPullRequestReview addPullRequestReviewThread], gh.mutations
    assert_equal 1, site.writes.size
  end

  def test_sync_with_apply_retries_when_nothing_was_applied
    site = seeded_site
    site.before_write = -> { site.touch(KEY, 'github/snapshot', {}) }
    capture_io { Commands.site_sync(site, KEY, github:, apply: 'private') }

    assert_equal 2, site.writes.size
  end

  def test_answer_appends_and_marks_answered
    site = seeded_site
    site.touch(KEY, 'threads/t1', { 'id' => 't1', 'status' => 'sent', 'messages' => [{ 'who' => 'reviewer', 'text' => 'why?', 'at' => 'x' }] })
    capture_io { Commands.answer(site, KEY, 't1', 'because', clock: -> { 'now' }) }

    data = site.doc(KEY, 'threads', 't1')['data']
    assert_equal 'answered', data['status']
    assert_equal({ 'who' => 'claude', 'text' => 'because', 'at' => 'now' }, data['messages'].last)
    assert_equal 2, data['messages'].size
    assert_equal 2, site.doc(KEY, 'threads', 't1')['version']
  end

  def test_answer_refuses_when_the_thread_changed
    site = seeded_site
    site.touch(KEY, 'threads/t1', { 'id' => 't1', 'status' => 'sent', 'messages' => [] })
    site.before_write = -> { site.touch(KEY, 'threads/t1', { 'id' => 't1', 'status' => 'held', 'messages' => [{ 'who' => 'reviewer' }] }) }
    error = assert_raises(Commands::Refused) { capture_io { Commands.answer(site, KEY, 't1', 'because') } }

    assert_equal 'thread t1 changed; re-read it with threads and answer the whole thread', error.message
    assert_equal 'held', site.doc(KEY, 'threads', 't1')['data']['status']
  end

  def test_threads_lists_id_version_and_data
    site = seeded_site
    site.touch(KEY, 'threads/t1', { 'id' => 't1' })
    out, = capture_io { Commands.threads(site, KEY) }

    assert_equal [{ 'id' => 't1', 'version' => 1, 'data' => { 'id' => 't1' } }], JSON.parse(out)
  end

  def test_threads_lists_sent_threads_first_by_their_last_reviewer_message_oldest_first
    site = seeded_site
    said = ->(*ats) { ats.map { |who, at| { 'who' => who, 'text' => 'x', 'at' => "2026-01-0#{at}T00:00:00Z" } } }
    site.touch(KEY, 'threads/t1', { 'id' => 't1', 'status' => 'answered', 'messages' => said.call(['reviewer', 1], ['claude', 2]) })
    site.touch(KEY, 'threads/t2', { 'id' => 't2', 'status' => 'sent', 'messages' => said.call(['reviewer', 4]) })
    site.touch(KEY, 'threads/t3', { 'id' => 't3', 'status' => 'sent', 'messages' => said.call(['reviewer', 1], ['claude', 2], ['reviewer', 3]) })
    site.touch(KEY, 'threads/t4', { 'id' => 't4', 'status' => 'held', 'messages' => said.call(['reviewer', 1]) })
    site.touch(KEY, 'threads/t5', { 'id' => 't5', 'status' => 'sent', 'messages' => said.call(['reviewer', 2], ['claude', 5]) })
    out, = capture_io { Commands.threads(site, KEY) }

    assert_equal %w[t5 t3 t2 t1 t4], JSON.parse(out).map { it['id'] }
  end

  def test_threads_says_when_the_checkout_is_at_another_head_than_the_page
    with_state_home do
      state = GenerateReviewArtifact::State.new(KEY)
      FileUtils.mkdir_p(File.join(state.dir, 'build'))
      File.write(File.join(state.dir, 'build', 'review-data.json'), JSON.generate('head' => { 'sha' => 'a' * 40 }))
      File.write(File.join(state.dir, 'checkout.json'), JSON.generate('dir' => state.dir, 'head_sha' => 'b' * 40))
      site = seeded_site
      out, err = capture_io { Commands.threads(site, KEY) }

      assert_equal [], JSON.parse(out)
      assert_equal "checkout is at bbbbbbbb, the page at aaaaaaaa: answers read code the page does not show; run checkout finish #{KEY}, then checkout up #{KEY}\n", err
      File.write(File.join(state.dir, 'checkout.json'), JSON.generate('dir' => state.dir, 'head_sha' => 'a' * 40))
      _out, err = capture_io { Commands.threads(site, KEY) }

      assert_equal '', err
    end
  end

  def test_write_docs_entries_carry_an_absolute_path_and_inline_data
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        Commands.write_docs('out', { 'findings/f1' => finding })
        entry = JSON.parse(File.read('out/writes.json')).first

        assert_equal File.join(File.realpath(dir), 'out/db/findings/f1.json'), File.realpath(entry['file_path'])
        assert entry['file_path'].start_with?('/')
        assert_equal finding, entry['data']
      end
    end
  end

  def test_built_page_inlines_the_shim
    page = Commands.render_page('pr' => { 'number' => 7 })

    refute_includes page, '<!-- site-shim -->'
    refute_includes page, 'data-comment-target'
    assert_includes page, '<title>PR #7 Review</title>'
    assert_includes page, File.read(File.join(Commands::PAGE_DIR, 'site-shim.js'))
    assert_operator page.index('window.claude = {'), :<, page.index("const S = {\n  data: null")
  end

  def test_built_page_inlines_the_vendored_markdown_libraries_before_the_app
    page = Commands.render_page('pr' => { 'number' => 7 })
    vendored = Dir[File.join(Commands::PAGE_DIR, 'vendor', '*.js')].sort

    assert_equal %w[marked-15.0.12.min.js purify-3.2.6.min.js], vendored.map { File.basename(it) }
    refute_includes page, '<!-- vendor -->'
    refute_match %r{<script src=}, page
    vendored.each { assert_operator page.index(File.read(it)), :<, page.index("const S = {\n  data: null") }
  end

  def shiki_name = "shiki-#{Digest::SHA256.hexdigest(File.read(File.join(Commands::PAGE_DIR, 'lazy', 'shiki.js')))[0, 16]}.js"

  def test_built_page_names_the_highlighter_without_inlining_it
    page = Commands.render_page('pr' => { 'number' => 7 })

    assert_includes page, %(<meta name="review-highlighter" content="#{shiki_name}">)
    refute_includes page, '<!-- highlighter -->'
    refute_includes page, File.read(File.join(Commands::PAGE_DIR, 'lazy', 'shiki.js'))
  end

  def test_publish_sends_only_the_highlighter_file_the_built_page_names
    site = FakeSite.new
    Dir.mktmpdir do |dir|
      build_dir(dir)
      File.write(File.join(dir, 'build', 'index.html'), '<head><meta name="review-highlighter" content="shiki-0123456789abcdef.js"></head>')
      File.write(File.join(dir, 'build', 'shiki-0123456789abcdef.js'), 'bundle')
      File.write(File.join(dir, 'build', 'shiki-fedcba9876543210.js'), 'stale')
      capture_io { Commands.publish(site, dir, github:) }

      assert_equal 'bundle', site.pages[KEY]['shiki-0123456789abcdef.js']
      refute site.pages[KEY].key?('shiki-fedcba9876543210.js')
    end
  end

  def test_publish_works_from_a_build_without_a_highlighter_file
    site = FakeSite.new
    Dir.mktmpdir do |dir|
      build_dir(dir)
      capture_io { Commands.publish(site, dir, github:) }

      assert_equal %w[index.html review-data.json], site.pages[KEY].keys.sort
    end
  end

  def test_page_only_sends_the_highlighter_file
    site = seeded_site
    site.put_page(KEY, { 'index.html' => '<html>old</html>', 'review-data.json' => JSON.generate(META) }, replace: true)
    capture_io { Commands.publish_page(site, KEY) }

    assert_equal File.read(File.join(Commands::PAGE_DIR, 'lazy', 'shiki.js')), site.pages[KEY][shiki_name]
  end

  def with_state_home
    Dir.mktmpdir do |dir|
      saved = ENV.to_h.slice('XDG_STATE_HOME')
      ENV['XDG_STATE_HOME'] = dir
      yield
    ensure
      ENV.delete('XDG_STATE_HOME')
      saved.each { |k, v| ENV[k] = v }
    end
  end

  def test_status_prints_the_state_and_whether_the_page_exists
    with_state_home do
      state = GenerateReviewArtifact::State.new(KEY)
      FileUtils.mkdir_p(state.dir)
      File.write(File.join(state.dir, 'url'), 'http://x/r/acme/shop/7/')
      File.write(File.join(state.dir, 'live-run.json'), JSON.generate('pid' => Process.pid, 'kind' => 'repro', 'started_at' => 't'))
      out = capture_io { Commands.status(seeded_site, KEY) }.first

      assert_includes out, "state_dir: #{state.dir}"
      assert_includes out, 'exists: true'
      assert_includes out, 'url: http://x/r/acme/shop/7/'
      assert_includes out, 'built_head: -'
      assert_includes out, "live_run: pid #{Process.pid} repro since t (alive)"
      assert_includes out, 'page: true'
    end
  end

  def test_status_json_is_one_object_and_resolves_a_bare_number
    with_state_home do
      out = capture_io { Commands.status(FakeSite.new, '7', json: true, current_repo: -> { 'acme/shop' }) }.first
      info = JSON.parse(out)

      assert_equal KEY, info['key']
      assert_equal false, info['exists']
      assert_equal false, info['page']
      assert_nil info['live_run']
    end
  end

  def test_status_with_an_unreachable_site_raises_unreachable
    site = FakeSite.new
    def site.page?(_key) = raise(GenerateReviewArtifact::Site::Unreachable, 'down')

    with_state_home do
      assert_raises(GenerateReviewArtifact::Site::Unreachable) { capture_io { Commands.status(site, KEY) } }
    end
  end

  def test_status_refuses_a_bad_reference
    with_state_home do
      assert_raises(Commands::Refused) { Commands.status(FakeSite.new, 'nonsense') }
    end
  end

  def test_list_prints_one_line_per_review_and_nothing_when_empty
    with_state_home do
      assert_equal '', capture_io { Commands.list }.first
      assert_equal [], JSON.parse(capture_io { Commands.list(json: true) }.first)

      state = GenerateReviewArtifact::State.new(KEY)
      FileUtils.mkdir_p(File.join(state.dir, 'build'))
      File.write(File.join(state.dir, 'build', 'review-data.json'), JSON.generate('head' => { 'sha' => 'abcdef0123456789' }))
      File.write(File.join(state.dir, 'url'), 'http://x/r/acme/shop/7/')
      FileUtils.mkdir_p(GenerateReviewArtifact::State.new('acme/shop/8').dir)

      assert_equal "acme/shop/7  built abcdef0123  url http://x/r/acme/shop/7/  live -\nacme/shop/8  built -  url -  live -\n", capture_io { Commands.list }.first
      assert_equal %w[acme/shop/7 acme/shop/8], JSON.parse(capture_io { Commands.list(json: true) }.first).map { it['key'] }
    end
  end
end

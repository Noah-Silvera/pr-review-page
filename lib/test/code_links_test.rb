require_relative 'code_links_fixture'
require_relative 'code_links_gem_fixture'
require_relative 'gem_archive_fixture'
require_relative '../code_links'
require_relative '../gem_links'

class CodeLinksTest < Minitest::Test
  Refused = GenerateReviewArtifact::Commands::Refused

  def repo = CodeLinksFixture.repo

  def links(main: true) = GenerateReviewArtifact::CodeLinks.new(git_dir: repo.git_dir, repo: 'acme/shop', head: repo.head, base: repo.base, main: main ? repo.main : nil)

  def blob(sha, path, anchor = '') = "https://github.com/acme/shop/blob/#{sha}/#{path}#{anchor}"

  def main_blob(path, anchor = '') = blob(repo.main, path, anchor)

  def head_blob(path, anchor = '') = blob(repo.head, path, anchor)

  def test_exact_path_with_a_line
    result = links.rewrite('see lib/tasks/validate.rake:3 here')

    assert_equal "see [lib/tasks/validate.rake:3](#{main_blob('lib/tasks/validate.rake', '#L3')}) here", result['text']
    assert_equal [{ 'ref' => 'lib/tasks/validate.rake:3', 'url' => main_blob('lib/tasks/validate.rake', '#L3') }], result['links']
    assert_empty result['unlinked']
  end

  def test_path_without_a_line_links_the_file
    assert_equal "[lib/tasks/validate.rake](#{main_blob('lib/tasks/validate.rake')})", links.rewrite('lib/tasks/validate.rake')['text']
  end

  def test_unique_suffix_match
    result = links.rewrite('spree/admin/x/_form.html.erb:64')

    assert_equal "[spree/admin/x/_form.html.erb:64](#{main_blob('app/views/spree/admin/x/_form.html.erb', '#L64')})", result['text']
  end

  def test_suffix_match_stops_at_a_segment_boundary
    result = links.rewrite('dmin/x/_form.html.erb')

    assert_empty result['links']
    assert_equal [{ 'ref' => 'dmin/x/_form.html.erb', 'reason' => 'not found' }], result['unlinked']
  end

  def test_ellipsis_segment_matches_one_or_more_directories
    result = links.rewrite('spree/.../_form.html.erb:2 and app/views/.../x/_form.html.erb')

    assert_equal [main_blob('app/views/spree/admin/x/_form.html.erb', '#L2'), main_blob('app/views/spree/admin/x/_form.html.erb')], result['links'].map { it['url'] }
  end

  def test_ellipsis_segment_never_matches_zero_directories
    assert_equal [{ 'ref' => 'shared/.../_row.html.erb', 'reason' => 'not found' }], links.rewrite('shared/.../_row.html.erb')['unlinked']
  end

  def test_ambiguous_suffix_is_left_alone
    result = links.rewrite('shared/_row.html.erb:2 and app/.../_row.html.erb')

    assert_equal 'shared/_row.html.erb:2 and app/.../_row.html.erb', result['text']
    assert_equal [{ 'ref' => 'shared/_row.html.erb:2', 'reason' => 'ambiguous: 2 candidates' }, { 'ref' => 'app/.../_row.html.erb', 'reason' => 'ambiguous: 2 candidates' }], result['unlinked']
  end

  def test_exact_path_wins_over_other_suffix_matches
    result = links.rewrite('app/models/thing.rb')

    assert_equal [head_blob('app/models/thing.rb')], result['links'].map { it['url'] }
  end

  def test_bare_name_uses_the_unique_file_the_pr_changed
    result = links.rewrite('player_controller.js lines 23-25')

    assert_equal "[player_controller.js lines 23-25](#{head_blob('app/javascript/player_controller.js', '#L23-L25')})", result['text']
  end

  def test_bare_name_prefers_the_changed_file_over_untouched_namesakes
    assert_equal [head_blob('app/models/thing.rb')], links.rewrite('thing.rb')['links'].map { it['url'] }
  end

  def test_bare_name_matching_two_changed_files_is_ambiguous
    result = links.rewrite('dup_spec.rb:2')

    assert_equal 'dup_spec.rb:2', result['text']
    assert_equal [{ 'ref' => 'dup_spec.rb:2', 'reason' => 'ambiguous: 2 candidates' }], result['unlinked']
  end

  def test_bare_name_the_pr_did_not_change_links_when_unique_in_the_tree
    assert_equal [main_blob('lib/tasks/validate.rake', '#L4')], links.rewrite('validate.rake:4')['links'].map { it['url'] }
  end

  def test_bare_name_the_pr_did_not_change_matching_two_files_is_ambiguous
    assert_equal [{ 'ref' => '_row.html.erb', 'reason' => 'ambiguous: 2 candidates' }], links.rewrite('_row.html.erb')['unlinked']
  end

  def test_bare_name_missing_from_the_tree_is_not_found
    assert_equal [{ 'ref' => 'nowhere.rake', 'reason' => 'not found' }], links.rewrite('nowhere.rake')['unlinked']
  end

  def test_bare_name_at_the_repository_root_is_an_exact_match
    assert_equal [main_blob('package.json')], links.rewrite('package.json')['links'].map { it['url'] }
  end

  def test_extension_must_end_at_a_word_boundary
    result = links.rewrite('see package.json and vendor/package.json')

    assert_equal ["[package.json](#{main_blob('package.json')})"], result['text'].scan(/\[[^\]]*\]\([^)]*\)/)
    assert_equal [{ 'ref' => 'vendor/package.json', 'reason' => 'not found' }], result['unlinked']
    refute_includes result['text'], 'package.js)'
  end

  def test_line_forms
    expected = {
      'order_extension.rb:482-487' => '#L482-L487',
      'order_extension.rb lines 482 to 487' => '#L482-L487',
      'order_extension.rb line 482' => '#L482',
      'order_extension.rb:482' => '#L482',
      'order_extension.rb lines 482–487' => '#L482-L487'
    }
    expected.each do |text, anchor|
      assert_equal "[#{text}](#{head_blob('app/models/order_extension.rb', anchor)})", links.rewrite(text)['text'], text
    end
  end

  def test_prose_after_a_path_is_not_a_line_suffix
    assert_equal "[order_extension.rb](#{head_blob('app/models/order_extension.rb')}) lines up", links.rewrite('order_extension.rb lines up')['text']
  end

  def test_trailing_punctuation_is_not_part_of_the_reference
    text = 'See spec/subscribers/order_subscriber_spec.rb:42. Also lib/tasks/validate.rake, (lib/tasks/validate.rake); lib/tasks/validate.rake: done'
    result = links.rewrite(text)
    spec_url = main_blob('spec/subscribers/order_subscriber_spec.rb', '#L42')
    rake_url = main_blob('lib/tasks/validate.rake')

    assert_equal "See [spec/subscribers/order_subscriber_spec.rb:42](#{spec_url}). Also [lib/tasks/validate.rake](#{rake_url}), ([lib/tasks/validate.rake](#{rake_url})); [lib/tasks/validate.rake](#{rake_url}): done", result['text']
  end

  def test_backticked_path_is_wrapped_whole
    result = links.rewrite('`invoice.rb:156` and `variants_component_spec.rb`')

    assert_equal "[`invoice.rb:156`](#{head_blob('app/models/invoice.rb', '#L156')}) and [`variants_component_spec.rb`](#{head_blob('spec/components/variants_component_spec.rb')})", result['text']
    assert_equal ['`invoice.rb:156`', '`variants_component_spec.rb`'], result['links'].map { it['ref'] }
  end

  def test_backticked_path_followed_by_a_line_phrase
    result = links.rewrite('in `player_controller.js` lines 23-25 we')

    assert_equal "in [`player_controller.js` lines 23-25](#{head_blob('app/javascript/player_controller.js', '#L23-L25')}) we", result['text']
  end

  def test_backticked_span_with_other_words_is_not_a_candidate
    result = links.rewrite('run `rake lib/tasks/validate.rake now`')

    assert_equal 'run `rake lib/tasks/validate.rake now`', result['text']
    assert_empty result['unlinked']
  end

  def test_lines_outside_the_file_are_left_unlinked
    result = links.rewrite('spree/admin/x/_form.html.erb:81 and spree/admin/x/_form.html.erb:70-90 and spree/admin/x/_form.html.erb:0 and spree/admin/x/_form.html.erb:9-3')

    assert_empty result['links']
    assert_equal ['lines outside the file'] * 4, result['unlinked'].map { it['reason'] }
  end

  def test_last_line_of_the_file_is_inside
    assert_equal [main_blob('app/views/spree/admin/x/_form.html.erb', '#L78-L80')], links.rewrite('spree/admin/x/_form.html.erb:78-80')['links'].map { it['url'] }
  end

  def test_line_count_is_the_heads
    assert_equal [head_blob('app/javascript/player_controller.js', '#L31')], links.rewrite('player_controller.js:31')['links'].map { it['url'] }
    assert_equal [{ 'ref' => 'player_controller.js:32', 'reason' => 'lines outside the file' }], links.rewrite('player_controller.js:32')['unlinked']
  end

  def test_fenced_code_is_untouched
    fenced = "```ruby\nlib/tasks/validate.rake:2\nFoo::Bar\n```\n~~~\n`invoice.rb`\n~~~\n````\n```\nlib/tasks/validate.rake\n````\n"
    result = links.rewrite("before lib/tasks/validate.rake\n#{fenced}after lib/tasks/validate.rake")
    rake = "[lib/tasks/validate.rake](#{main_blob('lib/tasks/validate.rake')})"

    assert_equal "before #{rake}\n#{fenced}after #{rake}", result['text']
    assert_equal 2, result['links'].size
    assert_empty result['unlinked']
  end

  def test_suggestion_fence_is_untouched
    text = "```suggestion\nrequire 'lib/tasks/validate.rake'\n```\n"

    assert_equal text, links.rewrite(text)['text']
  end

  def test_unclosed_fence_runs_to_the_end
    text = "```\nlib/tasks/validate.rake\nmore lib/tasks/validate.rake"

    assert_equal text, links.rewrite(text)['text']
  end

  def test_existing_links_images_and_urls_are_untouched
    text = "[lib/tasks/validate.rake](http://example.com/a) ![lib/tasks/validate.rake](x.png) https://github.com/acme/shop/blob/abc/lib/tasks/validate.rake:3 [`invoice.rb`](https://x.test/y)"
    result = links.rewrite(text)

    assert_equal text, result['text']
    assert_empty result['links']
    assert_empty result['unlinked']
  end

  def test_rewrite_is_idempotent
    text = "spree/admin/x/_form.html.erb:64 `invoice.rb:156` player_controller.js lines 23-25 `Product::PurgePagesJob` Foo::Bar `FooBar` dup_spec.rb KeyError\n```\nlib/tasks/validate.rake\n```\n"
    first = links.rewrite(text)
    second = links.rewrite(first['text'])

    assert_equal 6, first['links'].size
    assert_equal first['text'], second['text']
    assert_empty second['links']
  end

  def test_main_sha_for_a_file_identical_on_main_and_head
    assert_equal [main_blob('lib/tasks/validate.rake')], links.rewrite('lib/tasks/validate.rake')['links'].map { it['url'] }
  end

  def test_head_sha_for_a_file_the_pr_changed
    assert_equal [head_blob('app/javascript/player_controller.js')], links.rewrite('app/javascript/player_controller.js')['links'].map { it['url'] }
  end

  def test_head_sha_for_a_file_the_pr_added
    assert_equal [head_blob('app/models/added_by_pr.rb')], links.rewrite('app/models/added_by_pr.rb')['links'].map { it['url'] }
  end

  def test_head_sha_for_a_file_main_changed_since_the_base
    assert_equal [head_blob('app/models/main_changed.rb')], links.rewrite('app/models/main_changed.rb')['links'].map { it['url'] }
  end

  def test_head_sha_for_everything_without_a_main
    assert_equal [head_blob('lib/tasks/validate.rake')], links(main: false).rewrite('lib/tasks/validate.rake')['links'].map { it['url'] }
  end

  def test_lines_in_a_file_that_differs_between_the_given_commit_and_head_are_left_unlinked
    assert_equal [{ 'ref' => 'app/models/shifted.rb:5', 'reason' => 'version unclear' }], links.rewrite('app/models/shifted.rb:5', at: repo.first)['unlinked']
    assert_equal [head_blob('app/models/shifted.rb', '#L2')], links.rewrite('app/models/shifted.rb:2')['links'].map { it['url'] }
  end

  def test_a_file_that_differs_from_head_still_links_without_lines
    assert_equal [main_blob('app/models/shifted.rb')], links.rewrite('app/models/shifted.rb', at: repo.first)['links'].map { it['url'] }
  end

  def test_lines_in_a_file_the_same_at_the_given_commit_and_head_link_at_that_blob
    assert_equal [blob(repo.first, 'app/models/invoice.rb', '#L161')], links.rewrite('app/models/invoice.rb:161', at: repo.first)['links'].map { it['url'] }
  end

  def test_a_given_commit_missing_from_the_git_dir_is_refused
    error = assert_raises(Refused) { links.rewrite('app/models/invoice.rb', at: '0' * 40) }

    assert_match(/commit 0{40} is not in/, error.message)
  end

  def test_nested_namespace_constant
    result = links.rewrite('`Product::PurgePagesJob` runs')

    assert_equal "[`Product::PurgePagesJob`](#{main_blob('app/jobs/product/purge_pages_job.rb', '#L2')}) runs", result['text']
  end

  def test_acronym_constant
    assert_equal [main_blob('app/jobs/purge_cdn_cache_job.rb', '#L3')], links.rewrite('`PurgeCDNCacheJob`')['links'].map { it['url'] }
  end

  def test_constant_in_an_engine_and_in_concerns
    result = links.rewrite('`Shop::Checkout` and `Searchable` and Shop::Checkout')

    assert_equal [main_blob('engines/shop/app/services/shop/checkout.rb', '#L2'), main_blob('app/models/concerns/searchable.rb', '#L1'), main_blob('engines/shop/app/services/shop/checkout.rb', '#L2')],
                 result['links'].map { it['url'] }
  end

  def test_constant_with_two_candidate_files_is_left_alone
    result = links.rewrite('`DupThing`')

    assert_equal '`DupThing`', result['text']
    assert_equal [{ 'ref' => '`DupThing`', 'reason' => 'ambiguous: 2 candidates' }], result['unlinked']
  end

  def test_constant_without_its_namespace_links_to_its_unique_file
    assert_equal [main_blob('app/jobs/product/purge_pages_job.rb', '#L2')], links.rewrite('`PurgePagesJob`')['links'].map { it['url'] }
  end

  def test_constant_outside_the_autoload_roots_links_to_its_unique_file
    assert_equal [main_blob('spec/support/stray_helper.rb', '#L1')], links.rewrite('`StrayHelper`')['links'].map { it['url'] }
  end

  def test_a_namespace_must_match_the_path
    assert_equal [{ 'ref' => 'Spree::Refund', 'reason' => 'not found' }], links.rewrite('Spree::Refund')['unlinked']
    assert_equal [main_blob('app/serializers/v2/refund.rb', '#L2')], links.rewrite('`Refund`')['links'].map { it['url'] }
  end

  def test_constants_without_a_file_are_left_alone
    result = links.rewrite('`KeyError` and Faraday::ConnectionFailed and `::Net::HTTP`')

    assert_equal '`KeyError` and Faraday::ConnectionFailed and `::Net::HTTP`', result['text']
    assert_equal ['not found'] * 3, result['unlinked'].map { it['reason'] }
  end

  def test_constant_whose_file_has_no_definition
    assert_equal [{ 'ref' => '`NoDef`', 'reason' => 'no definition' }], links.rewrite('`NoDef`')['unlinked']
  end

  def test_bare_namespaced_constant_in_prose_is_linked
    result = links.rewrite('Calls Foo::Bar and Foo::Bar.')

    assert_equal "Calls [Foo::Bar](#{main_blob('lib/foo/bar.rb', '#L2')}) and [Foo::Bar](#{main_blob('lib/foo/bar.rb', '#L2')}).", result['text']
  end

  def test_a_method_on_a_namespaced_constant_without_that_method_links_the_constant
    result = links.rewrite('Calls Foo::Bar.call, then Foo::Bar#run.')

    assert_equal "Calls [Foo::Bar](#{main_blob('lib/foo/bar.rb', '#L2')}).call, then [Foo::Bar](#{main_blob('lib/foo/bar.rb', '#L2')})#run.", result['text']
    assert_empty result['unlinked']
  end

  def test_bare_camel_case_without_a_definition_is_not_a_candidate
    result = links.rewrite('OrderSubscriber breaks and KeyError too')

    assert_equal 'OrderSubscriber breaks and KeyError too', result['text']
    assert_empty result['unlinked']
  end

  def test_backticked_camel_case_links_at_the_class_line
    assert_equal "[`FooBar`](#{main_blob('app/models/foo_bar.rb', '#L3')})", links.rewrite('`FooBar`')['text']
  end

  def test_method_references_are_not_constant_candidates
    text = '`Foo#bar` and `Foo.bar` and `FooBar#baz`'
    result = links.rewrite(text)

    assert_equal text, result['text']
    assert_equal ['`Foo#bar`', '`Foo.bar`', '`FooBar#baz`'], result['unlinked'].map { it['ref'] }
  end

  def test_unknown_extensions_are_not_candidates
    text = 'Rails.logger and e.g. user.name and 1.5.x'

    assert_equal text, links.rewrite(text)['text']
    assert_empty links.rewrite(text)['unlinked']
  end

  def test_empty_and_nil_text
    assert_equal({ 'text' => '', 'links' => [], 'unlinked' => [] }, links.rewrite(nil))
    assert_equal '', links.rewrite('')['text']
  end

  def test_missing_shas_are_refused
    missing = '0' * 40
    error = assert_raises(Refused) { GenerateReviewArtifact::CodeLinks.new(git_dir: repo.git_dir, repo: 'acme/shop', head: missing, base: repo.base) }

    assert_includes error.message, missing
    assert_raises(Refused) { GenerateReviewArtifact::CodeLinks.new(git_dir: repo.git_dir, repo: 'acme/shop', head: repo.head, base: missing) }
    assert_raises(Refused) { GenerateReviewArtifact::CodeLinks.new(git_dir: repo.git_dir, repo: 'acme/shop', head: repo.head, base: repo.base, main: missing) }
    assert_raises(Refused) { GenerateReviewArtifact::CodeLinks.new(git_dir: repo.git_dir, repo: 'acme/shop', head: '--bad', base: repo.base) }
    assert_raises(Refused) { GenerateReviewArtifact::CodeLinks.new(git_dir: File.join(repo.dir, 'nope'), repo: 'acme/shop', head: repo.head, base: repo.base) }
  end

  GEM_BLOB = 'https://github.com/lostisland/faraday/blob/%s/lib/faraday/error.rb'

  def gem_repo = CodeLinksGemFixture.repo

  def with_gems(fetcher = GemArchiveFixture.faraday_fetcher, repo: gem_repo, check: nil)
    Dir.mktmpdir do |cache|
      gems = GenerateReviewArtifact::GemLinks.new(fetcher:, cache_dir: cache)
      yield GenerateReviewArtifact::CodeLinks.new(git_dir: repo.git_dir, repo: 'acme/shop', head: repo.head, base: repo.base, gems:, check:), fetcher
    end
  end

  def test_a_gem_constant_links_to_its_definition_on_github
    with_gems do |links, _|
      result = links.rewrite('`Faraday::ConnectionFailed` and Faraday::Error')

      assert_equal "[`Faraday::ConnectionFailed`](#{format(GEM_BLOB, 'a' * 40)}#L5) and [Faraday::Error](#{format(GEM_BLOB, 'a' * 40)}#L2)", result['text']
      assert_empty result['unlinked']
    end
  end

  def test_a_gem_constant_the_lockfile_gems_do_not_define_stays_not_found
    with_gems do |links, _|
      assert_equal [{ 'ref' => 'Faraday::Missing', 'reason' => 'not found' }], links.rewrite('Faraday::Missing')['unlinked']
    end
  end

  def test_a_gem_reason_is_reported_as_the_unlinked_reason
    with_gems do |links, _|
      assert_equal [{ 'ref' => 'Sidekiq::Limiter', 'reason' => 'no public source: sidekiq-ent' }], links.rewrite('Sidekiq::Limiter')['unlinked']
    end
  end

  def test_a_gem_constant_without_a_namespace_never_asks_the_gems
    with_gems do |links, fetcher|
      assert_equal [{ 'ref' => '`Error`', 'reason' => 'not found' }], links.rewrite('`Error`')['unlinked']
      assert_empty fetcher.calls
    end
  end

  def test_repository_constants_never_ask_the_gems
    with_gems do |links, fetcher|
      assert_equal "[Shop::Order](https://github.com/acme/shop/blob/#{gem_repo.head}/app/models/shop/order.rb#L2)", links.rewrite('Shop::Order')['text']
      assert_empty fetcher.calls
    end
  end

  def test_ambiguous_and_undefined_repository_constants_never_ask_the_gems
    with_gems do |links, fetcher|
      assert_equal [{ 'ref' => 'Shop::Twin', 'reason' => 'ambiguous: 2 candidates' }, { 'ref' => 'Shop::Empty', 'reason' => 'no definition' }], links.rewrite('Shop::Twin and Shop::Empty')['unlinked']
      assert_empty fetcher.calls
    end
  end

  def test_without_a_gemfile_lock_at_the_commit_the_gems_are_not_asked
    with_gems do |links, fetcher|
      assert_equal [{ 'ref' => 'Faraday::ConnectionFailed', 'reason' => 'not found' }], links.rewrite('Faraday::ConnectionFailed', at: gem_repo.base)['unlinked']
      assert_empty fetcher.calls
    end
  end

  def test_without_a_gemfile_lock_anywhere_the_gems_are_not_asked
    fetcher = GemArchiveFixture.faraday_fetcher
    with_gems(fetcher, repo: repo) do |links, _|
      assert_equal [{ 'ref' => 'Faraday::ConnectionFailed', 'reason' => 'not found' }], links.rewrite('Faraday::ConnectionFailed')['unlinked']
    end
    assert_empty fetcher.calls
  end

  def test_without_gems_a_gem_constant_stays_not_found
    result = GenerateReviewArtifact::CodeLinks.new(git_dir: gem_repo.git_dir, repo: 'acme/shop', head: gem_repo.head, base: gem_repo.base).rewrite('Faraday::ConnectionFailed')

    assert_equal [{ 'ref' => 'Faraday::ConnectionFailed', 'reason' => 'not found' }], result['unlinked']
  end

  def test_gem_links_go_through_the_check_with_the_gem_repository_and_blob
    asked = []
    check = lambda do |*args|
      asked << args
      nil
    end
    with_gems(check:) do |links, _|
      links.rewrite('Faraday::ConnectionFailed and Faraday::ConnectionFailed and Faraday::Error')
    end

    assert_equal [['lostisland/faraday', 'a' * 40, 'lib/faraday/error.rb', GenerateReviewArtifact::GemIndex.blob_sha(GemArchiveFixture::ERROR_SOURCE)]], asked
  end

  def test_a_gem_link_the_check_rejects_is_left_unlinked
    with_gems(check: ->(*) { 'not on GitHub' }) do |links, _|
      result = links.rewrite('Faraday::ConnectionFailed')

      assert_empty result['links']
      assert_equal [{ 'ref' => 'Faraday::ConnectionFailed', 'reason' => 'not on GitHub' }], result['unlinked']
    end
  end

  def test_a_gem_link_is_idempotent
    with_gems do |links, _|
      first = links.rewrite('Faraday::ConnectionFailed')

      assert_empty links.rewrite(first['text'])['links']
    end
  end
end

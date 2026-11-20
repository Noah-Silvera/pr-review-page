require_relative 'code_links_fixture'
require_relative 'code_links_versions_fixture'
require_relative '../code_links'

class CodeLinksShortRefsTest < Minitest::Test
  SPEC = 'spec/subscribers/order_subscriber_spec.rb'.freeze
  FORM = 'app/views/spree/admin/x/_form.html.erb'.freeze
  RAKE = 'lib/tasks/validate.rake'.freeze

  def repo = CodeLinksFixture.repo

  def versions = CodeLinksVersionsFixture.repo

  def links = GenerateReviewArtifact::CodeLinks.new(git_dir: repo.git_dir, repo: 'acme/shop', head: repo.head, base: repo.base)

  def rewrite(text, file: nil) = links.rewrite(text, at: repo.head, file:)

  def blob(path, anchor = '') = "https://github.com/acme/shop/blob/#{repo.head}/#{path}#{anchor}"

  def versioned(path, sha, anchor = '') = "https://github.com/acme/shop/blob/#{sha}/#{path}#{anchor}"

  def urls(text, file: nil) = rewrite(text, file:)['links'].map { it['url'] }

  def unlinked(text, file: nil) = rewrite(text, file:)['unlinked']

  def short_links(text, **) = rewrite(text, **)['links'].reject { it['ref'].include?('/') }

  def test_a_colon_and_lines_link_to_the_one_file_named_before_it
    result = rewrite("See #{SPEC} then :40.")

    assert_equal [blob(SPEC), blob(SPEC, '#L40')], result['links'].map { it['url'] }
    assert_equal ':40', result['links'].last['ref']
    assert_equal "See [#{SPEC}](#{blob(SPEC)}) then [:40](#{blob(SPEC, '#L40')}).", result['text']
  end

  def test_a_colon_range_links_the_range
    assert_equal [blob(SPEC), blob(SPEC, '#L44-L50')], urls("In #{SPEC} the loop at :44-50 is wrong.")
  end

  def test_an_extension_form_picks_the_named_file_with_that_extension
    assert_equal [blob(SPEC), blob(FORM), blob(SPEC, '#L30'), blob(FORM, '#L60')], urls("Both #{SPEC} and #{FORM} matter, but .rb:30 breaks and .erb:60 too.")
  end

  def test_a_compound_extension_matches_the_end_of_the_file_name
    assert_equal [blob(SPEC), blob(FORM), blob(FORM, '#L19')], urls("Both #{SPEC} and #{FORM}, see .html.erb:19.")
  end

  def test_a_line_word_links_with_any_case
    assert_equal [blob(RAKE, '#L5'), blob(RAKE, '#L6')], short_links("In #{RAKE}, line 5. Line 6 too.").map { it['url'] }
  end

  def test_lines_words_link_ranges_in_every_spelling
    text = "In #{RAKE}: lines 2-4, lines 3 to 5 and lines 6–8."

    assert_equal [blob(RAKE, '#L2-L4'), blob(RAKE, '#L3-L5'), blob(RAKE, '#L6-L8')], short_links(text).map { it['url'] }
  end

  def test_template_line_picks_the_template_over_a_later_named_file
    assert_equal [blob(FORM), blob(SPEC), blob(FORM, '#L15')], urls("Open #{FORM} and #{SPEC}; template line 15 is wrong.")
  end

  def test_template_line_accepts_the_finding_file_when_it_is_a_template
    assert_equal [blob(FORM, '#L15')], urls('The template line 15 is wrong.', file: FORM)
  end

  def test_a_backticked_short_reference_is_wrapped_with_its_ticks
    result = rewrite("See #{SPEC}, `:40` here.")

    assert_equal "See [#{SPEC}](#{blob(SPEC)}), [`:40`](#{blob(SPEC, '#L40')}) here.", result['text']
    assert_equal '`:40`', result['links'].last['ref']
  end

  def test_the_finding_file_is_used_when_the_paragraph_names_none
    assert_equal [blob(RAKE, '#L5')], urls('It breaks at line 5.', file: RAKE)
    assert_equal [blob(RAKE, '#L5')], urls('It breaks at :5.', file: RAKE)
  end

  def test_two_named_files_with_no_name_in_the_sentence_are_unclear
    assert_equal [{ 'ref' => 'line 5', 'reason' => 'file unclear' }], unlinked("In #{RAKE} and #{SPEC}, line 5.")
  end

  def test_a_named_file_and_the_finding_file_with_no_name_in_the_sentence_are_unclear
    assert_equal [{ 'ref' => 'line 5', 'reason' => 'file unclear' }], unlinked("See #{RAKE}, line 5.", file: SPEC)
  end

  def test_a_backticked_name_in_the_sentence_picks_the_file_whose_cited_lines_contain_it
    check = ->(text) { GenerateReviewArtifact::CodeLinks.new(git_dir: versions.git_dir, repo: 'acme/shop', head: versions.head, base: versions.parent).rewrite(text, at: versions.head, file: 'app/player.js') }

    assert_equal [versioned('app/player.js', versions.head, '#L5')], check.call("See app/same.rb. Here `three` is set at line 5.")['links'].map { it['url'] }.last(1)
    assert_equal [versioned('app/player.js', versions.head, '#L5')], check.call("See app/same.rb, where `three` is set at line 5.")['links'].map { it['url'] }.last(1)
    assert_equal [{ 'ref' => 'line 5', 'reason' => 'file unclear' }], check.call('See app/same.rb, where `missing` is set at line 5.')['unlinked']
  end

  def test_a_backticked_name_missing_from_the_only_candidates_cited_lines_is_unclear
    links = GenerateReviewArtifact::CodeLinks.new(git_dir: versions.git_dir, repo: 'acme/shop', head: versions.head, base: versions.parent)

    assert_equal [{ 'ref' => 'line 5', 'reason' => 'file unclear' }], links.rewrite('See app/same.rb, where `three` is set at line 5.', at: versions.head)['unlinked']
    assert_equal [versioned('app/same.rb', versions.head, '#L5')], links.rewrite('See app/same.rb, where it ends at line 5.', at: versions.head)['links'].map { it['url'] }.last(1)
  end

  def test_a_named_file_counts_whether_or_not_it_linked
    assert_equal [{ 'ref' => 'lib/tasks/validate.rake:99', 'reason' => 'lines outside the file' }, { 'ref' => 'line 20', 'reason' => 'lines outside the file' }], unlinked("See #{RAKE}:99, line 20.")
  end

  def test_an_ambiguous_named_file_does_not_count
    assert_equal [blob(RAKE, '#L3')], urls('Both _row.html.erb and :3', file: RAKE).last(1)
  end

  def test_a_short_reference_in_a_file_that_differs_between_versions_follows_the_version_rules
    at = versions.finding
    check = ->(text, file: nil) { GenerateReviewArtifact::CodeLinks.new(git_dir: versions.git_dir, repo: 'acme/shop', head: versions.head, base: versions.parent, main: versions.main).rewrite(text, at:, file:) }

    assert_equal [versioned('app/player.js', versions.main, '#L2-L3')], check.call("At #{at} see :2-3.", file: 'app/player.js')['links'].map { it['url'] }
    assert_equal [versioned('app/player.js', versions.parent, '#L2-L3')], check.call("Before #{at}^ see :2-3.", file: 'app/player.js')['links'].map { it['url'] }
    assert_equal [{ 'ref' => ':2-3', 'reason' => 'version unclear' }], check.call('See :2-3.', file: 'app/player.js')['unlinked']
    assert_equal [versioned('app/player.js', versions.head, '#L2-L3')], check.call("At #{versions.head} see app/player.js, then :2-3.")['links'].map { it['url'] }.last(1)
  end

  def test_the_same_short_reference_in_two_paragraphs_resolves_to_each_paragraphs_file
    assert_equal [blob(RAKE), blob(RAKE, '#L5'), blob(SPEC), blob(SPEC, '#L5')], urls("See #{RAKE} :5.\n\nSee #{SPEC} :5.\n")
  end

  def test_no_file_in_the_paragraph_and_no_finding_file_is_unlinked
    result = rewrite('See :40.')

    assert_empty result['links']
    assert_equal 'See :40.', result['text']
    assert_equal [{ 'ref' => ':40', 'reason' => 'no file named' }], result['unlinked']
  end

  def test_an_extension_filter_that_nothing_matches_is_unlinked
    assert_equal [{ 'ref' => '.erb:5', 'reason' => 'no file named' }], unlinked("See #{RAKE} and .erb:5.", file: SPEC)
    assert_equal [{ 'ref' => 'template line 5', 'reason' => 'no file named' }], unlinked("See #{RAKE} and template line 5.", file: SPEC)
  end

  def test_lines_beyond_the_file_are_unlinked
    assert_equal [{ 'ref' => 'line 11', 'reason' => 'lines outside the file' }], unlinked("See #{RAKE}, line 11.")
    assert_equal [{ 'ref' => 'line 3', 'reason' => 'lines outside the file' }], unlinked('The log has line 3 of it.', file: 'app/models/no_def.rb')
  end

  def test_a_file_named_in_the_previous_paragraph_does_not_count
    assert_equal [{ 'ref' => ':40', 'reason' => 'no file named' }], unlinked("See #{SPEC}.\n\nThen :40 appears.")
    assert_equal [blob(SPEC), blob(RAKE, '#L5')], urls("See #{SPEC}.\n\nThen :5 appears.", file: RAKE)
  end

  def test_a_bare_number_is_never_a_reference
    result = rewrite("There are 42 items, 3 of them, 10-20 too and 12:30.\n", file: RAKE)

    assert_empty result['links']
    assert_empty result['unlinked']
    assert_equal "There are 42 items, 3 of them, 10-20 too and 12:30.\n", result['text']
  end

  def test_a_full_path_reference_is_not_matched_twice
    result = rewrite("See #{SPEC}:40 and #{FORM}:2-3 and `#{RAKE}:4`.")

    assert_equal [blob(SPEC, '#L40'), blob(FORM, '#L2-L3'), blob(RAKE, '#L4')], result['links'].map { it['url'] }
    assert_empty result['unlinked']
  end

  def test_a_short_reference_inside_a_fenced_block_is_untouched
    fenced = "```\n:5 line 5 #{SPEC}:3\n```\n"
    result = rewrite("#{fenced}See :5.\n", file: RAKE)

    assert_equal "#{fenced}See [:5](#{blob(RAKE, '#L5')}).\n", result['text']
    assert_equal [blob(RAKE, '#L5')], result['links'].map { it['url'] }
  end

  def test_a_file_named_inside_a_fence_does_not_count
    assert_equal [{ 'ref' => ':5', 'reason' => 'no file named' }], unlinked("```\n#{SPEC}\n```\nSee :5.\n")
  end

  def test_a_second_run_changes_nothing
    first = rewrite("See #{SPEC} :40, lines 2-3 and `:5`.\n\nOr #{RAKE}, line 20, .rb:2.\n", file: FORM)
    second = rewrite(first['text'], file: FORM)

    assert_equal first['text'], second['text']
    assert_empty second['links']
  end

  def test_a_second_run_keeps_a_named_file_that_is_now_inside_a_link
    first = rewrite("See #{RAKE}, line 20.", file: SPEC)
    second = rewrite(first['text'], file: SPEC)

    assert_equal [{ 'ref' => 'line 20', 'reason' => 'file unclear' }], first['unlinked']
    assert_equal first['text'], second['text']
    assert_empty second['links']
    assert_equal first['unlinked'], second['unlinked']
  end

  def test_review_app_urls_are_left_alone
    app = 'https://shop-pr-11466.example.com'
    text = "Open #{app}/configure/widget16 then #{app}/admin/products/widget-16/edit, see [the configurator](#{app}/configure/widget16) and #{app}/#{SPEC}:40."
    result = rewrite(text)

    assert_equal text, result['text']
    assert_empty result['links']
    assert_empty result['unlinked']
  end
end

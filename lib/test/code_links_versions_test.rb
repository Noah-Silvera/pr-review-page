require_relative 'code_links_versions_fixture'
require_relative '../code_links'

class CodeLinksVersionsTest < Minitest::Test
  def repo = CodeLinksVersionsFixture.repo

  def links(check: nil) = GenerateReviewArtifact::CodeLinks.new(git_dir: repo.git_dir, repo: 'acme/shop', head: repo.head, base: repo.parent, main: repo.main, check:)

  def blob(sha, path, anchor = '') = "https://github.com/acme/shop/blob/#{sha}/#{path}#{anchor}"

  def linked(text) = links.rewrite(text, at: repo.finding)['links'].map { it['url'] }

  def unclear(text) = links.rewrite(text, at: repo.finding)['unlinked']

  def test_a_sha_for_the_finding_commit_links_there_and_to_main_when_main_has_the_same_blob
    assert_equal [blob(repo.main, 'app/player.js', '#L2-L3')], linked("At #{repo.finding} the call is in app/player.js:2-3.")
  end

  def test_a_sha_followed_by_a_caret_names_the_parent
    assert_equal [blob(repo.parent, 'app/player.js', '#L2-L3')], linked("Before #{repo.finding}^ it read app/player.js:2-3.")
  end

  def test_an_abbreviated_sha_names_its_commit
    assert_equal [blob(repo.head, 'app/player.js', '#L2-L3')], linked("On #{repo.head[0, 9]} see app/player.js:2-3.")
  end

  def test_an_explicit_head_sha_links_at_the_head
    assert_equal [blob(repo.head, 'app/player.js', '#L2-L3')], linked("At #{repo.head} see app/player.js:2-3.")
  end

  def test_lines_that_read_the_same_everywhere_link_at_the_finding_commit
    assert_equal [blob(repo.finding, 'app/same.rb', '#L2-L3')], linked('See app/same.rb:2-3.')
  end

  def test_lines_that_differ_between_versions_are_not_identical_lines
    assert_equal [{ 'ref' => 'app/same.rb:5', 'reason' => 'version unclear' }], unclear('See app/same.rb:5.')
  end

  def test_an_identifier_only_the_finding_commit_lines_contain_picks_the_finding_commit
    assert_equal [blob(repo.main, 'app/player.js', '#L2-L3')], linked('`changed_only` runs at app/player.js:2-3.')
  end

  def test_an_identifier_only_the_parent_lines_contain_picks_the_parent
    assert_equal [blob(repo.parent, 'app/player.js', '#L2-L3')], linked('`parent_only()` was called at app/player.js:2-3.')
  end

  def test_an_identifier_only_the_head_lines_contain_picks_the_head
    assert_equal [blob(repo.head, 'app/player.js', '#L2-L3')], linked('`head_only` marks app/player.js:2-3.')
  end

  def test_identifiers_come_from_the_same_sentence_only
    assert_equal [{ 'ref' => 'app/player.js:2-3', 'reason' => 'version unclear' }], unclear('`changed_only` is new. See app/player.js:2-3.')
    assert_equal [blob(repo.main, 'app/player.js', '#L2-L3')], linked('Nothing here. `changed_only` runs at app/player.js:2-3. Done.')
  end

  def test_a_path_span_is_not_an_identifier
    assert_equal [{ 'ref' => 'app/player.js:2-3', 'reason' => 'version unclear' }], unclear('`app/head_only.rb:1` and app/player.js:2-3').select { it['ref'] == 'app/player.js:2-3' }
  end

  def test_stoplisted_and_short_words_are_not_identifiers
    assert_equal [{ 'ref' => 'app/player.js:2-3', 'reason' => 'version unclear' }], unclear('`const` and `me` at app/player.js:2-3.')
  end

  def test_no_sha_and_no_identifier_is_unclear
    result = links.rewrite('See app/player.js:2-3.', at: repo.finding)

    assert_empty result['links']
    assert_equal 'See app/player.js:2-3.', result['text']
    assert_equal [{ 'ref' => 'app/player.js:2-3', 'reason' => 'version unclear' }], result['unlinked']
  end

  def test_an_identifier_two_versions_contain_is_unclear
    assert_equal [{ 'ref' => 'app/player.js:2-3', 'reason' => 'version unclear' }], unclear('`three` is set at app/player.js:2-3.')
  end

  def test_two_shas_naming_two_candidates_are_unclear_even_with_an_identifier
    assert_equal [{ 'ref' => 'app/player.js:2-3', 'reason' => 'version unclear' }], unclear("Between #{repo.finding} and #{repo.head} `changed_only` moved at app/player.js:2-3.")
  end

  def test_a_sha_in_another_sentence_is_not_counted
    assert_equal [{ 'ref' => 'app/player.js:2-3', 'reason' => 'version unclear' }], unclear("Fixed in #{repo.head}. See app/player.js:2-3.")
  end

  def test_a_sha_that_is_not_a_candidate_falls_through_to_the_identifier_rule
    assert_equal [blob(repo.main, 'app/player.js', '#L2-L3')], linked("Not #{repo.main}: `changed_only` runs at app/player.js:2-3.")
    assert_equal [{ 'ref' => 'app/player.js:2-3', 'reason' => 'version unclear' }], unclear("Not #{repo.main} at app/player.js:2-3.")
  end

  def test_a_sha_that_is_not_a_candidate_falls_through_to_identical_lines
    assert_equal [blob(repo.finding, 'app/same.rb', '#L1-L4')], linked("Not #{repo.main} at app/same.rb:1-4.")
  end

  def test_hex_looking_words_that_are_not_commits_are_ignored
    assert_equal [blob(repo.finding, 'app/same.rb', '#L2')], linked('The effaced decade at app/same.rb:2.')
  end

  def test_a_range_outside_the_picked_version_is_not_linked
    assert_equal [{ 'ref' => 'app/player.js:6-7', 'reason' => 'lines outside the file' }], unclear("At #{repo.finding} see app/player.js:6-7.")
    assert_equal [blob(repo.head, 'app/player.js', '#L6-L7')], linked("At #{repo.head} see app/player.js:6-7.")
  end

  def test_the_github_check_runs_against_the_picked_versions_blob
    asked = []
    check = lambda do |*args|
      asked << args
      nil
    end
    links(check:).rewrite("Before #{repo.finding}^ see app/player.js:2-3.", at: repo.finding)

    assert_equal [['acme/shop', repo.parent, 'app/player.js', CodeLinksFixture.git(repo.dir, 'rev-parse', "#{repo.parent}:app/player.js")]], asked
  end

  def test_a_failed_check_leaves_the_reference_unlinked
    result = links(check: ->(*) { 'not on GitHub' }).rewrite("At #{repo.head} see app/player.js:2-3.", at: repo.finding)

    assert_empty result['links']
    assert_equal [{ 'ref' => 'app/player.js:2-3', 'reason' => 'not on GitHub' }], result['unlinked']
  end

  def test_the_same_reference_in_two_sentences_resolves_separately
    result = links.rewrite("At #{repo.head} see app/player.js:2-3. Before #{repo.finding}^ see app/player.js:2-3.\n", at: repo.finding)

    assert_equal [blob(repo.head, 'app/player.js', '#L2-L3'), blob(repo.parent, 'app/player.js', '#L2-L3')], result['links'].map { it['url'] }
  end

  def test_the_sentence_is_scoped_per_line
    result = links.rewrite("At #{repo.head}\nsee app/player.js:2-3.\n", at: repo.finding)

    assert_equal [{ 'ref' => 'app/player.js:2-3', 'reason' => 'version unclear' }], result['unlinked']
  end

  def test_a_bare_file_name_picks_a_version_the_same_way
    assert_equal [blob(repo.parent, 'app/player.js', '#L2-L3')], linked("At #{repo.finding}^ see player.js:2-3.")
  end
end

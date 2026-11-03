require 'minitest/autorun'
require 'tmpdir'
require_relative '../local_terms'

class LocalTermsTest < Minitest::Test
  LT = GenerateReviewArtifact::LocalTerms

  def test_load_skips_comments_and_blank_lines
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'terms.txt')
      File.write(path, "# header\n\nbin/internal-tool\nscratch-dirs/\nbin/internal-tool\n")

      assert_equal %w[bin/internal-tool scratch-dirs/], LT.load(path)
    end
  end

  def test_load_without_a_list_checks_nothing
    assert_empty LT.load('/nonexistent/terms.txt')
  end

  def test_problems_name_each_finding_and_its_terms
    entries = [['f1', 'see scratch-dirs/x and bin/internal-tool'], ['f2', 'clean text']]

    assert_equal ["f1: contains 'bin/internal-tool', 'scratch-dirs/', which is on the local terms list"], LT.problems(entries, %w[bin/internal-tool scratch-dirs/], -> { '' })
  end

  def test_a_term_the_pr_itself_uses_is_allowed
    assert_empty LT.problems([['f1', 'db:sample:load skips it']], ['db:sample:load'], -> { "task 'db:sample:load' do" })
  end

  def test_the_pr_text_is_read_only_when_something_matched
    assert_empty LT.problems([['f1', 'clean']], ['bin/internal-tool'], -> { flunk 'read the PR text' })
  end
end

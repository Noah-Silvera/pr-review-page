require 'minitest/autorun'
require_relative '../anchor'
require_relative '../schema'

class AnchorTest < Minitest::Test
  def test_right_lines_counts_context_and_added_lines_only
    patch = "@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n@@ -10,1 +10,2 @@\n x\n+y\n\\ No newline at end of file"

    assert_equal [1, 2, 3, 10, 11], GenerateReviewArtifact::Anchor.right_lines(patch).to_a
  end

  def test_relocate_prefers_the_same_line_then_a_unique_match
    text = "x\ndup\ntarget\ndup\n"

    assert_equal 3, GenerateReviewArtifact::Anchor.relocate(text, 3, 'target')
    assert_equal 3, GenerateReviewArtifact::Anchor.relocate(text, 1, 'target')
    assert_nil GenerateReviewArtifact::Anchor.relocate(text, 1, 'dup')
    assert_nil GenerateReviewArtifact::Anchor.relocate(text, 1, 'gone')
  end
end

class SchemaTest < Minitest::Test
  def valid
    { 'pr' => { 'repo' => 'acme/shop', 'number' => 7 },
      'findings' => [{ 'id' => 'f1', 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified', 'commit' => 'abc',
                       'file' => 'a.rb', 'line' => 2, 'subject' => 'S', 'discussion' => 'D' }] }
  end

  def test_a_valid_document_has_no_problems
    assert_empty GenerateReviewArtifact::Schema.problems(valid)
  end

  def test_unknown_labels_and_bad_lines_are_reported
    doc = valid
    doc['findings'][0].merge!('label' => 'bug', 'line' => 0)

    assert_equal 2, GenerateReviewArtifact::Schema.problems(doc).size
  end

  def test_body_puts_the_label_first_and_a_suggestion_block_last
    body = GenerateReviewArtifact::Schema.body_for(valid['findings'][0].merge('suggestion_code' => 'fixed'))

    assert_equal "**issue (blocking):** S\n\nD\n\n```suggestion\nfixed\n```", body
  end
end

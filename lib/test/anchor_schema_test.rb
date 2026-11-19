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

  def test_added_lines_counts_only_plus_rows_on_the_right_side
    patch = "@@ -1,3 +1,4 @@\n a\n-b\n+B\n+C\n c\n@@ -10,1 +11,2 @@\n x\n+y\n\\ No newline at end of file"

    assert_equal [2, 3, 12], GenerateReviewArtifact::Anchor.added_lines(patch).to_a
  end

  def test_left_line_shifts_by_hunk_sizes_and_maps_context_one_to_one
    patch = "@@ -2,3 +2,4 @@\n a\n+new\n b\n-gone\n@@ -20,1 +19,1 @@\n z"
    anchor = GenerateReviewArtifact::Anchor

    assert_equal 1, anchor.left_line(patch, 1)
    assert_equal 2, anchor.left_line(patch, 2)
    assert_nil anchor.left_line(patch, 3)
    assert_equal 3, anchor.left_line(patch, 4)
    assert_equal 8, anchor.left_line(patch, 8)
    assert_equal 20, anchor.left_line(patch, 19)
    assert_equal 21, anchor.left_line(patch, 20)
  end

  def test_map_line_follows_unchanged_lines_and_lands_a_changed_one_in_its_place
    anchor = GenerateReviewArtifact::Anchor
    old = "a\nb\ntarget\nc\nd\n"

    assert_equal 4, anchor.map_line(old, "a\nnew\nb\nfixed\nc\nd\n", 3)
    assert_equal 1, anchor.map_line(old, "a\nnew\nb\nfixed\nc\nd\n", 1)
    assert_equal 6, anchor.map_line(old, "a\nnew\nb\nfixed\nc\nd\n", 5)
    assert_equal 3, anchor.map_line(old, "a\nb\nc\nd\n", 3)
    assert_equal 2, anchor.map_line(old, "a\nb\n", 4)
    assert_equal 5, anchor.map_line(old, "a\nb\nunrelated\nmore\ntarget!\nc\nd\n", 3)
    assert_equal 4, anchor.map_line("if\nintro\nheading x\nend\nlist\n", "if\nintro2\nend\nheading y\nlist\n", 3)
    assert_nil anchor.map_line(nil, old, 3)
    assert_nil anchor.map_line(old, '', 3)
  end

  def test_left_line_handles_pure_insertions_and_a_missing_patch
    anchor = GenerateReviewArtifact::Anchor

    assert_equal 3, anchor.left_line("@@ -0,0 +1,2 @@\n+a\n+b", 5)
    assert_equal 4, anchor.left_line(nil, 4)
  end
end

class SchemaTest < Minitest::Test
  def valid
    { 'pr' => { 'repo' => 'acme/shop', 'number' => 7 },
      'findings' => [{ 'id' => 'f1', 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified', 'commit' => 'abc',
                       'file' => 'a.rb', 'line' => 2, 'subject' => 'S', 'discussion' => 'D', 'impact' => 'I', 'behavior_claim' => true }] }
  end

  def test_a_valid_document_has_no_problems
    assert_empty GenerateReviewArtifact::Schema.problems(valid)
  end

  def test_a_finding_without_impact_is_refused
    doc = valid
    doc['findings'][0]['impact'] = ' '

    assert_equal ['findings[0].impact is required'], GenerateReviewArtifact::Schema.problems(doc)
  end

  def test_praise_needs_no_impact
    doc = valid
    doc['findings'][0].merge!('label' => 'praise').delete('impact')

    assert_empty GenerateReviewArtifact::Schema.problems(doc)
  end

  def test_a_draft_needs_no_impact
    doc = valid
    doc['findings'][0].delete('impact')

    assert_empty GenerateReviewArtifact::Schema.problems(doc, draft: true)
  end

  def test_the_comment_body_never_carries_the_impact
    finding = valid['findings'][0].merge('impact' => 'charges a customer twice')

    refute_includes GenerateReviewArtifact::Schema.body_for(finding), 'charges a customer twice'
  end

  def test_a_finding_without_behavior_claim_is_refused
    doc = valid
    doc['findings'][0].delete('behavior_claim')

    assert_equal ['findings[0].behavior_claim must be true or false'], GenerateReviewArtifact::Schema.problems(doc)
  end

  def test_a_non_boolean_behavior_claim_is_refused
    doc = valid
    doc['findings'][0]['behavior_claim'] = 'yes'

    assert_equal ['findings[0].behavior_claim must be true or false'], GenerateReviewArtifact::Schema.problems(doc)
  end

  def test_a_draft_and_praise_still_need_behavior_claim
    doc = valid
    doc['findings'][0].merge!('label' => 'praise').delete('behavior_claim')

    assert_equal ['findings[0].behavior_claim must be true or false'], GenerateReviewArtifact::Schema.problems(doc, draft: true)
    assert_equal ['findings[0].behavior_claim must be true or false'], GenerateReviewArtifact::Schema.problems(doc)
  end

  def test_false_is_a_valid_behavior_claim
    doc = valid
    doc['findings'][0]['behavior_claim'] = false

    assert_empty GenerateReviewArtifact::Schema.problems(doc)
  end

  def test_reproduction_steps_must_be_a_string_when_present
    doc = valid
    doc['findings'][0]['reproduction_steps'] = ['1. open the cart']

    assert_equal ['findings[0].reproduction_steps must be a string'], GenerateReviewArtifact::Schema.problems(doc)
    doc['findings'][0]['reproduction_steps'] = '1. open the cart'
    assert_empty GenerateReviewArtifact::Schema.problems(doc)
  end

  def test_the_comment_body_never_carries_the_behavior_fields
    finding = valid['findings'][0].merge('reproduction_steps' => '1. open the cart twice')
    body = GenerateReviewArtifact::Schema.body_for(finding)

    refute_includes body, 'open the cart twice'
    refute_includes body, 'behavior'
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

  def with_finding(attrs)
    doc = valid
    doc['findings'][0].merge!(attrs)
    GenerateReviewArtifact::Schema.problems(doc)
  end

  def test_deferred_is_valid_with_and_without_deferred_to
    assert_empty with_finding('tag' => 'deferred')
    assert_empty with_finding('tag' => 'deferred', 'deferred_to' => 'layer 3 (S2)')
  end

  def test_a_leftover_deferred_to_on_a_retagged_finding_stays_valid_and_out_of_the_body
    assert_empty with_finding('tag' => 'blocking', 'deferred_to' => 'layer 3')
    finding = valid['findings'][0].merge('tag' => 'blocking', 'deferred_to' => 'layer 3')
    assert_equal "**issue (blocking):** S\n\nD", GenerateReviewArtifact::Schema.body_for(finding)
  end

  def test_deferred_to_must_be_a_non_empty_string
    assert_equal ['findings[0].deferred_to must be a non-empty string'], with_finding('tag' => 'deferred', 'deferred_to' => 3)
    assert_equal ['findings[0].deferred_to must be a non-empty string'], with_finding('tag' => 'deferred', 'deferred_to' => ' ')
  end

  def test_body_names_the_layer_a_finding_is_deferred_to
    finding = valid['findings'][0].merge('tag' => 'deferred', 'deferred_to' => 'layer 3 (S2)')

    assert_equal "**issue (deferred to layer 3 (S2)):** S\n\nD", GenerateReviewArtifact::Schema.body_for(finding)
    assert_equal "**issue (deferred):** S\n\nD", GenerateReviewArtifact::Schema.body_for(finding.except('deferred_to'))
  end
end

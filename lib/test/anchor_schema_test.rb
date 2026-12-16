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
                       'file' => 'a.rb', 'line' => 2, 'subject' => 'S', 'explanation' => 'E', 'impact' => 'I', 'behavior_claim' => true }] }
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

  def test_unknown_labels_and_bad_lines_are_reported
    doc = valid
    doc['findings'][0].merge!('label' => 'bug', 'line' => 0)

    assert_equal 2, GenerateReviewArtifact::Schema.problems(doc).size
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

  def test_a_leftover_deferred_to_on_a_retagged_finding_stays_valid
    assert_empty with_finding('tag' => 'blocking', 'deferred_to' => 'layer 3')
  end

  def test_pre_existing_is_a_tag
    assert_empty with_finding('tag' => 'pre-existing')
  end

  def test_deferred_to_must_be_a_non_empty_string
    assert_equal ['findings[0].deferred_to must be a non-empty string'], with_finding('tag' => 'deferred', 'deferred_to' => 3)
    assert_equal ['findings[0].deferred_to must be a non-empty string'], with_finding('tag' => 'deferred', 'deferred_to' => ' ')
  end

  def test_discussion_is_an_alias_for_explanation
    doc = valid
    doc['findings'][0]['discussion'] = doc['findings'][0].delete('explanation')

    assert_empty GenerateReviewArtifact::Schema.problems(doc)
  end

  def test_an_explanation_is_required
    doc = valid
    doc['findings'][0].delete('explanation')

    assert_equal ['findings[0].explanation is required'], GenerateReviewArtifact::Schema.problems(doc)
  end

  def test_root_cause_needs_a_string_and_a_basis_that_is_not_proven
    assert_empty with_finding('root_cause' => 'the guard reads a stale flag', 'root_cause_basis' => 'traced')
    assert_empty with_finding('root_cause' => 'the guard reads a stale flag', 'root_cause_basis' => 'hypothesis')
    assert_equal ['findings[0].root_cause must be a string'], with_finding('root_cause' => ['x'], 'root_cause_basis' => 'traced')
    assert_equal ['findings[0].root_cause_basis is required when root_cause is set'], with_finding('root_cause' => 'cause')
    assert_equal ['findings[0].root_cause_basis "guess" not in proven|traced|hypothesis'], with_finding('root_cause' => 'cause', 'root_cause_basis' => 'guess')
  end

  def test_proven_is_refused_in_a_findings_file_without_a_reproduced_reproduction
    problems = with_finding('root_cause' => 'cause', 'root_cause_basis' => 'proven')

    assert_equal 1, problems.size
    assert_includes problems.first, 'proven needs a reproduction with verdict reproduced'
    assert_includes problems.first, 'findings edit --root-cause-basis proven'
    refute_empty with_finding('root_cause' => 'cause', 'root_cause_basis' => 'proven', 'reproductions' => [reproduction('verdict' => 'not_reproduced')])
  end

  def test_proven_is_accepted_with_a_reproduced_reproduction
    assert_empty with_finding('root_cause' => 'cause', 'root_cause_basis' => 'proven', 'reproductions' => [reproduction])
  end

  def reproduction(attrs = {})
    { 'name' => 'spec', 'title' => 'Request spec', 'verdict' => 'reproduced',
      'runs' => [{ 'label' => 'tip of PR', 'commit' => 'abc1234', 'expected' => 'pass', 'result' => 'fail' }] }.merge(attrs)
  end

  def test_reproductions_take_any_command_and_any_target
    walk = reproduction('name' => 'walk', 'title' => 'Walked the steps on the review app', 'command' => 'open the page',
                        'runs' => [{ 'label' => 'review app', 'url' => 'https://qa.example.com/x', 'result' => 'fail', 'screenshots' => ['one.jpg'] }])
    skipped = { 'name' => 'curl', 'title' => 'curl the endpoint', 'verdict' => 'not_attempted', 'reason' => 'needs production data' }

    assert_empty with_finding('reproductions' => [reproduction('files' => [{ 'path' => 'spec/a_spec.rb', 'text' => 'it {}' }], 'links' => [{ 'label' => 'branch', 'url' => 'https://github.com/a/b/tree/c' }]), walk, skipped])
  end

  def test_reproductions_are_checked
    assert_equal ['findings[0].reproductions must be a list'], with_finding('reproductions' => {})
    assert_equal ['findings[0].reproductions names must be unique'], with_finding('reproductions' => [reproduction, reproduction])
    assert_equal ['findings[0].reproductions[0].name must match \\A[a-z0-9][a-z0-9-]{0,39}\\z'], with_finding('reproductions' => [reproduction('name' => 'Spec')])
    assert_equal ['findings[0].reproductions[0].reason is required when the verdict is not_attempted'], with_finding('reproductions' => [reproduction('verdict' => 'not_attempted', 'runs' => [])])
    assert_equal ['findings[0].reproductions[0].runs needs at least one run when the verdict is reproduced'], with_finding('reproductions' => [reproduction('runs' => [])])
    run = ->(attrs) { with_finding('reproductions' => [reproduction('runs' => [{ 'label' => 'x', 'result' => 'fail' }.merge(attrs)])]) }

    assert_equal ['findings[0].reproductions[0].runs[0].result "red" not in pass|fail|error'], run.('result' => 'red')
    assert_equal ['findings[0].reproductions[0].runs[0].url must start with https://'], run.('url' => 'http://x')
    assert_equal ['findings[0].reproductions[0].runs[0] has both a commit and a url; give one target'], run.('commit' => 'abc1234', 'url' => 'https://x')
    assert_equal ['findings[0].reproductions[0].runs[0].screenshots must be a list of image paths'], run.('screenshots' => ['a.gif'])
    assert_equal ['findings[0].reproductions[0].links[0].url must start with https://'], with_finding('reproductions' => [reproduction('links' => [{ 'label' => 'x', 'url' => 'javascript:x' }])])
  end

  def written?(text) = GenerateReviewArtifact::Schema.written?(text)

  def test_text_is_written_only_when_something_other_than_marker_blocks_remains
    repro = "<!-- repro:start f1 -->\n<details>spec</details>\n<!-- repro:end f1 -->"
    fix = "<!-- fix:start f1 -->\n```suggestion\nx\n```\n<!-- fix:end f1 -->"

    refute written?(nil)
    refute written?('')
    refute written?("  \n\t ")
    refute written?(repro)
    refute written?(fix)
    refute written?("#{repro}\n\n#{fix}\n")
    assert written?("Looks wrong.\n\n#{repro}")
    assert written?("#{fix}\n\nbecause")
    assert written?('Looks wrong.')
  end

  def test_a_block_with_a_different_id_at_the_end_is_not_removed
    assert written?("<!-- repro:start f1 -->\nx\n<!-- repro:end f2 -->")
  end
  def test_removed_lines_maps_old_line_numbers_to_their_text
    patch = "@@ -3,4 +3,3 @@\n c3\n-old4\n-old5\n+new4\n c6\n@@ -20,2 +19,2 @@\n-old20\n+new19\n c21"

    assert_equal({ 4 => 'old4', 5 => 'old5', 20 => 'old20' }, GenerateReviewArtifact::Anchor.removed_lines(patch))
  end

  def test_removed_lines_of_a_patch_without_removals_is_empty
    assert_empty GenerateReviewArtifact::Anchor.removed_lines("@@ -1,2 +1,3 @@\n a\n+b\n c")
  end

end

require 'minitest/autorun'
require_relative '../dismissed'

class DismissedTest < Minitest::Test
  Dismissed = GenerateReviewArtifact::Dismissed

  def doc(**overrides)
    { 'source' => 'claude', 'file' => 'app.rb', 'subject' => 'Missing nil check', 'decision' => 'dropped',
      'dropped_at' => '2026-11-26T10:00:00Z' }.merge(overrides.transform_keys(&:to_s))
  end

  def raised(**overrides)
    { 'file' => 'app.rb', 'subject' => 'Missing nil check' }.merge(overrides.transform_keys(&:to_s))
  end

  def test_matches_the_same_file_and_subject
    assert Dismissed.match?(raised, [doc])
  end

  def test_ignores_case_punctuation_and_spacing_in_the_subject
    assert Dismissed.match?(raised(subject: '  missing   NIL check. '), [doc])
  end

  def test_does_not_match_another_file
    refute Dismissed.match?(raised(file: 'other.rb'), [doc])
  end

  def test_does_not_match_another_subject
    refute Dismissed.match?(raised(subject: 'Unused argument'), [doc])
  end

  def test_matches_a_finding_the_reviewer_wrote_and_dismissed
    assert Dismissed.match?(raised, [doc(source: 'reviewer')])
  end

  def test_does_not_match_a_finding_that_is_open
    refute Dismissed.match?(raised, [doc(decision: 'open')])
  end

  def test_does_not_match_a_restored_finding_that_kept_its_dropped_at
    refute Dismissed.match?(raised, [doc(decision: 'open', dropped_at: '2026-11-26T10:00:00Z')])
  end

  def test_does_not_match_a_candidate_claude_ruled_out
    refute Dismissed.match?(raised, [doc(dropped_at: nil)])
  end

  def test_does_not_match_a_comment_imported_from_github
    refute Dismissed.match?(raised, [doc(source: 'github')])
  end

  def test_does_not_match_a_finding_dropped_because_its_comment_was_deleted_on_github
    refute Dismissed.match?(raised, [doc(deleted_on_github_at: '2026-11-27T09:00:00Z')])
  end

  def test_an_empty_subject_never_matches
    refute Dismissed.match?(raised(subject: ' .. '), [doc(subject: '')])
  end

  def test_a_missing_file_and_subject_does_not_raise
    refute Dismissed.match?({}, [doc(file: nil, subject: nil)])
  end
end

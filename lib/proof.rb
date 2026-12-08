module GenerateReviewArtifact
  module Proof
    SPEC_DECISIVE = %w[fixed partly not_fixed].freeze
    WALK_DECISIVE = %w[fixed not_fixed].freeze
    OPPOSITE = { 'fixed' => 'looks_not_fixed', 'not_fixed' => 'looks_fixed' }.freeze

    module_function

    def combine(spec:, walk:, reading:, behavior_claim:)
      return { 'verdict' => reading == 'looks_not_fixed' ? reading : 'checked_in_diff', 'decided_by' => ['reading'], 'walk' => walk } unless behavior_claim
      raise ArgumentError, 'a behaviour finding cannot be checked_in_diff' if reading == 'checked_in_diff'

      walk_out = SPEC_DECISIVE.include?(spec) && walk == 'none' ? 'not_needed' : walk
      return conflict(%w[spec walk], walk_out) if opposed?(spec, walk)

      decider = SPEC_DECISIVE.include?(spec) ? ['spec', spec] : (['walk', walk] if WALK_DECISIVE.include?(walk))
      return alone(reading, walk_out) unless decider
      return conflict([decider.first, 'reading'], walk_out) if reading == OPPOSITE[decider.last]

      { 'verdict' => decider.last, 'decided_by' => [decider.first], 'walk' => walk_out }
    end

    def opposed?(spec, walk) = (spec == 'fixed' && walk == 'not_fixed') || (spec == 'not_fixed' && walk == 'fixed')

    def conflict(decided_by, walk) = { 'verdict' => 'conflict', 'decided_by' => decided_by, 'walk' => walk }

    def alone(reading, walk)
      return { 'verdict' => reading, 'decided_by' => ['reading'], 'walk' => walk } if %w[looks_fixed looks_not_fixed].include?(reading)

      { 'verdict' => 'cant_tell', 'decided_by' => [], 'walk' => walk }
    end
  end
end

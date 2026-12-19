require 'digest'

module GenerateReviewArtifact
  module FindingIdentity
    module_function

    def normalize(subject) = subject.to_s.downcase.gsub(/[^[:alnum:]]+/, ' ').strip

    def fingerprint(finding) = Digest::SHA256.hexdigest("#{finding['file']}\0#{normalize(finding['subject'])}")[0, 16]

    def carried(finding) = finding['fingerprint'].to_s.match?(/\A\h{16}\z/) ? finding['fingerprint'] : fingerprint(finding)

    def collisions(ops, existing)
      current = existing.select { it['collection'] == 'findings' }.to_h { [it['id'], it['data']] }
      ops.filter_map do |op|
        old = op['collection'] == 'findings' && current[op['id']]
        next unless old && old['fingerprint'] && op['data']['fingerprint'] && old['fingerprint'] != op['data']['fingerprint']

        [op['id'], old, op['data']]
      end
    end
  end
end

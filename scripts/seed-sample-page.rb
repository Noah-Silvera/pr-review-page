require 'uri'
require_relative '../lib/test/sample_review'
require_relative '../lib/site'

LOCAL_HOSTS = %w[localhost 127.0.0.1 ::1].freeze

index = ARGV.index('--site')
site_url = index && ARGV[index + 1]
unless site_url
  warn 'usage: scripts/seed-sample-page.rb --site <http://127.0.0.1:port>'
  exit 2
end

host = begin
  URI(site_url).hostname
rescue URI::InvalidURIError
  nil
end
unless LOCAL_HOSTS.include?(host)
  warn "seed: refused: #{site_url} is not a local site; only localhost, 127.0.0.1 or ::1 is seeded"
  exit 1
end

begin
  SampleReview.seed(GenerateReviewArtifact::Site.new(site_url, page_base: site_url))
rescue GenerateReviewArtifact::Site::Unreachable, GenerateReviewArtifact::Site::Error, GenerateReviewArtifact::Commands::Refused => e
  warn "seed: #{e.message}"
  exit 1
end

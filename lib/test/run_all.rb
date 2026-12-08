require 'tmpdir'
require 'fileutils'

home = Dir.mktmpdir('review-page-test-home')
ENV['HOME'] = home
%w[XDG_CONFIG_HOME XDG_STATE_HOME XDG_CACHE_HOME REVIEW_PAGE_SKILL_VERSION].each { ENV.delete(it) }
at_exit { FileUtils.rm_rf(home) }

Dir[File.join(__dir__, '*_test.rb')].sort.each { |file| require file }

require_relative 'code_links_fixture'

module CodeLinksGemFixture
  Repo = Struct.new(:dir, :git_dir, :base, :head)

  LOCKFILE = <<~LOCK.freeze
    GEM
      remote: https://enterprise.contribsys.com/
      specs:
        sidekiq-ent (7.3.0)

    GEM
      remote: https://rubygems.org/
      specs:
        faraday (2.14.0)
          json
  LOCK

  module_function

  def repo = @repo ||= build

  def build
    dir = File.realpath(Dir.mktmpdir)
    Minitest.after_run { FileUtils.rm_rf(dir) }
    CodeLinksFixture.git(dir, 'init', '-q', '-b', 'trunk')
    base = CodeLinksFixture.commit(dir, { 'app/models/shop/order.rb' => "module Shop\n  class Order\n  end\nend\n", 'app/models/shop/empty.rb' => "x = 1\n",
                                          'app/models/shop/twin.rb' => "module Shop\n  class Twin\n  end\nend\n", 'engines/e/app/models/shop/twin.rb' => "module Shop\n  class Twin\n  end\nend\n" }, 'base')
    head = CodeLinksFixture.commit(dir, { 'Gemfile.lock' => LOCKFILE }, 'lock')
    Repo.new(dir, File.join(dir, '.git'), base, head)
  end
end

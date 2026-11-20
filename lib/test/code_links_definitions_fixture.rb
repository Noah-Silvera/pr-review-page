require_relative 'code_links_fixture'

module CodeLinksDefinitionsFixture
  Repo = Struct.new(:dir, :git_dir, :base, :head, :main)

  module_function

  def repo = @repo ||= build

  def build
    dir = File.realpath(Dir.mktmpdir)
    Minitest.after_run { FileUtils.rm_rf(dir) }
    CodeLinksFixture.git(dir, 'init', '-q', '-b', 'trunk')
    base = CodeLinksFixture.commit(dir, base_files, 'base')
    CodeLinksFixture.git(dir, 'checkout', '-q', '-b', 'feature')
    head = CodeLinksFixture.commit(dir, head_files, 'pr')
    CodeLinksFixture.git(dir, 'checkout', '-q', 'trunk')
    main = CodeLinksFixture.commit(dir, { 'app/models/main_only.rb' => "class MainOnly\nend\n" }, 'main moved on')
    Repo.new(dir, File.join(dir, '.git'), base, head, main)
  end

  def base_files
    {
      'app/models/widget.rb' => widget,
      'app/models/gadget.rb' => gadget,
      'app/models/other.rb' => other,
      'app/services/billing/invoice_service.rb' => "module Billing\n  class InvoiceService\n    DEFAULT_CURRENCY = 'USD'\n\n    def charge\n    end\n  end\nend\n",
      'app/subscribers/order_subscriber.rb' => "class OrderSubscriber\n  def call\n  end\nend\n",
      'app/jobs/twin_job.rb' => "class TwinJob\nend\n",
      'lib/twin_job.rb' => "module Tools\n  class TwinJob\n  end\nend\n",
      'app/javascript/player.js' => "function fetch_all_items() {}\n"
    }
  end

  def head_files
    { 'app/services/changed_service.rb' => "class ChangedService\n  def sync_inventory\n  end\n\n  def dup_helper\n  end\n\n  def dup_helper\n  end\nend\n" }
  end

  def widget
    <<~RUBY
      class Widget
        MAX_RETRIES = 3
        TIMEOUT_SECONDS = 30
        SAME = 1
        SAME = 2
        NOT_ASSIGNED == 4

        def self.build
        end

        def render
        end

        def ready?
        end

        def name=(value)
        end

        def duplicated
        end

        def duplicated
        end

        class << self
          def lookup
          end
        end
      end
    RUBY
  end

  def gadget = "class Gadget\n  def render\n  end\n\n  def gadget_only_method\n  end\nend\n"

  def other = "class Other\n  MAX_RETRIES = 5\n\n  def stray_method\n  end\nend\n"
end

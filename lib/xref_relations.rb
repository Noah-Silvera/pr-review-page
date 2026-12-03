module GenerateReviewArtifact
  module XrefRelations
    KINDS = {
      'call' => 'method', 'ruby.super' => 'method', 'ruby.send' => 'method', 'ruby.alias' => 'method',
      'rails.callback' => 'method', 'rails.mailer_call' => 'method', 'rails.job' => 'method',
      'ruby.const' => 'constant', 'vc.preview' => 'constant',
      'rails.factory' => 'factory', 'rails.factory_model' => 'factory',
      'rails.described_class' => 'tests',
      'rails.association' => 'association',
      'rails.render_partial' => 'partial',
      'rails.action_view' => 'renders', 'rails.render_view' => 'renders', 'rails.mailer_view' => 'renders', 'rails.layout' => 'renders',
      'vc.template' => 'template',
      'rails.route_helper' => 'route', 'rails.route_action' => 'route',
      'rails.i18n' => 'i18n',
      'rails.config_key' => 'config',
      'js.import' => 'import', 'js.call' => 'method', 'js.extends' => 'extends'
    }.freeze

    module_function

    def fold(edges, changed:, read:)
      scope = changed.to_set
      unmapped = Hash.new(0)
      groups = {}
      edges.each do |edge|
        kind = map_kind(edge['kind'])
        next unmapped[edge['kind']] += 1 unless kind

        from = edge['from']
        to = edge['to']
        next if from['path'] == to['path']
        next unless scope.include?(from['path']) || (!to['gem'] && scope.include?(to['path']))

        (groups[[from['path'], to['gem'], to['path'], kind]] ||= []) << edge
      end
      texts = {}
      folded = groups.map do |(from_path, gem, to_path, kind), sites|
        verified = gem ? [] : sites.select { verified?(it) }
        shown = verified.empty? ? sites : verified
        first = shown.min_by { [it['from']['line'].to_i, it['from']['col'].to_i] }
        to = { 'path' => to_path, 'line' => first['to']['line'] }
        to = { 'gem' => gem }.merge(to) if gem
        row = { 'from' => { 'path' => from_path, 'line' => first['from']['line'] }, 'to' => to,
                'kind' => kind, 'why' => why(texts, from_path, first['from']['line'], read), 'sure' => !verified.empty?, 'count' => shown.size }
        row['source'] = sites.any? { it['source'] == 'official' } ? 'official' : 'interim' if sites.any? { it.key?('source') }
        row['basis'] = gem ? 'gem' : (sites.any? { it['via'] == 'runtime' } ? 'runtime' : 'guess') if verified.empty?
        row
      end
      { 'edges' => folded.sort_by { [it['from']['path'], "#{it['to']['gem']}/#{it['to']['path']}", it['kind']] }, 'unmapped' => unmapped }
    end

    VERIFIED = [nil, 'index', 'convention', 'guess/receiver', 'guess/unique', 'lsp'].freeze

    def verified?(edge) = VERIFIED.include?(edge['via'])

    def map_kind(kind)
      return 'stimulus' if kind.to_s.start_with?('stimulus.')

      KINDS[kind]
    end

    def why(texts, path, line, read)
      texts[path] = read.call(path)&.lines&.map(&:chomp) unless texts.key?(path)
      text = line && line >= 1 ? texts[path]&.at(line - 1) : nil
      shown = text.to_s.strip
      shown.length > 120 ? "#{shown[0, 120]}…" : shown
    end
  end
end

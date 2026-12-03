# frozen_string_literal: true

require "set"

module SchemaReaper
  # Ties introspection + scanning + runtime data + analyzers together.
  class Runner
    SEVERITY_RANK = { high: 0, medium: 1, low: 2 }.freeze

    REMOVAL_TYPES = %i[dead_column always_null_column single_value_column unused_index duplicate_index].freeze

    # only / except - analyzer type names (strings or symbols) to restrict the
    #                 run to, or to leave out. Unknown names raise Error.
    # min_confidence  - drop findings below this; defaults to the config key.
    def initialize(config: Config.load, root: Dir.pwd, introspector: nil, runtime: nil,
                   only: nil, except: nil, min_confidence: nil)
      @config = config
      @root = root
      @introspector = introspector
      @runtime = runtime
      @only = names(only)
      @except = names(except)
      @min_confidence = min_confidence || config.min_confidence
      load_plugins
    end

    def run(&progress)
      selected = analyzers
      progress&.call(1, "Reading database schema")
      db = schema
      warn_missing_query_history(db, &progress) if selected.include?(Analyzers::UnusedIndex)
      progress&.call(2, "Scanning application code")
      scan = Static::Scanner.new(@config, root: @root).scan(table_names: db.tables.to_set(&:name))
      progress&.call(3, "Analyzing findings")
      ctx = analysis_context(db, scan)
      findings = selected.flat_map { |klass| klass.new(ctx).call }
      eligible = kept_in_code(findings, scan.keeps).select { |f| f.confidence >= @min_confidence }
      dedupe(eligible).sort_by { |f| [-f.confidence, f.id] }
    end

    # Analyzer types this run covers, as strings, or nil when every analyzer
    # runs. Callers that persist results (the baseline) use it to leave the
    # other analyzers' records alone.
    def selected_types
      return nil if @only.nil? && @except.nil?

      analyzers.map { |k| k.type.to_s }
    end

    def history_scope
      { "analyzers" => analyzers.map { |klass| klass.type.to_s }.sort, "min_confidence" => @min_confidence }
    end

    private

    def analysis_context(db, scan)
      Analyzers::Context.new(
        schema: db,
        used_tokens: scan.tokens,
        scan: scan,
        runtime: runtime_report,
        gem_columns: gem_columns(db),
        gem_owned_tables: gem_owned_tables,
        config: @config
      )
    end

    # `# schema_reaper:keep TARGET` in code silences a finding. TARGET is a
    # column (any table), table.column, a table (every finding on it) or an
    # index name.
    def kept_in_code(findings, keeps)
      return findings if keeps.empty?

      findings.reject do |f|
        targets = [f.table, f.column, f.index, f.column && "#{f.table}.#{f.column}"].compact.map(&:downcase)
        targets.any? { |t| keeps.key?(t) }
      end
    end

    def names(list)
      list && Array(list).flat_map { |n| n.to_s.split(",") }.map { |n| n.strip.to_sym }.reject(&:empty?)
    end

    # Plugins load in #initialize, so the registry is complete by the time
    # the names are checked -- a custom analyzer can be selected like a core one.
    def analyzers
      all = Analyzers::Registry.all
      known = all.map(&:type)
      unknown = ((@only || []) + (@except || [])) - known
      raise Error, "unknown analyzer(s): #{unknown.join(", ")} (known: #{known.join(", ")})" if unknown.any?

      all.select { |k| @only.nil? || @only.include?(k.type) }
         .reject { |k| @except&.include?(k.type) }
    end

    # Silently reporting nothing would look like a clean bill of health, so say
    # why the unused-index analyzer sat this run out.
    def warn_missing_query_history(db)
      return if db.query_history?

      yield nil, nil if block_given?
      Reporters::Console.new.notice(
        "unused_index skipped — only #{db.index_scan_total} scan(s) across " \
        "#{db.index_count} indexes, so there is no query history to judge by. " \
        "Run against a database that has served production traffic."
      )
    end

    def dedupe(findings)
      removal, independent = findings.partition { |f| REMOVAL_TYPES.include?(f.type) }
      dead_tables = independent.select { |f| f.type == :dead_table }.to_set(&:table)
      independent + collapse_targets(removal.reject { |f| dead_tables.include?(f.table) })
    end

    # Several analyzers can flag the same physical column or index (e.g.
    # dead_column + always_null_column). Keep the highest-confidence finding per
    # target so it is reported -- and its bytes counted -- exactly once, but note
    # the other analyzers that agreed.
    def collapse_targets(findings)
      findings.group_by(&:target_key).map do |_key, group|
        winner = group.max_by { |f| [f.confidence, -SEVERITY_RANK.fetch(f.severity, 9)] }
        also = group.map(&:type).uniq - [winner.type]
        winner.evidence += ["also flagged by: #{also.join(", ")}"] if also.any?
        winner
      end
    end

    def schema
      return @introspector.call if @introspector

      Introspect::Postgres.new(@config.database_url, schemas: @config.schemas).call
    end

    def runtime_report
      return @runtime if @runtime

      Runtime::Report.load(@config.runtime_log)
    end

    def gem_columns(db)
      return {} unless @config.gem_awareness?

      GemAwareness.reserved_columns(
        installed: GemAwareness.installed_gems,
        tables: db.tables
      )
    end

    def gem_owned_tables
      return Set.new unless @config.gem_awareness?

      GemAwareness.owned_tables(installed: GemAwareness.installed_gems)
    end

    def load_plugins
      @config.require_paths.each do |path|
        require(File.expand_path(path, @root))
      end
    end
  end
end

# frozen_string_literal: true

require "thor"
require_relative "../schema_reaper"
require_relative "cli/baseline_support"
require_relative "reporters/scan_progress"

module SchemaReaper
  # Command-line entry point. See `exe/schema_reaper`.
  class CLI < Thor
    include BaselineSupport

    def self.exit_on_failure?
      true
    end

    class_option :config, type: :string, default: ".schema_reaper.yml",
                          desc: "path to config file"
    class_option :color, type: :boolean, default: nil,
                         desc: "force colour on/off (default: auto)"
    class_option :only, type: :array, desc: "run only these analyzers (e.g. dead_column unused_index)"
    class_option :except, type: :array, desc: "skip these analyzers"

    desc "scan", "Scan schema + code and report dead weight"
    option :format, type: :string, default: "table",
                    enum: %w[table json markdown sarif]
    option :ci, type: :boolean, default: false,
                desc: "exit non-zero on findings not in the baseline"
    option :record, type: :boolean, default: false,
                    desc: "append this run to the history log"
    option :min_confidence, type: :numeric,
                            desc: "hide findings below this confidence (default: min_confidence in config, 0.0)"
    def scan
      findings = scan_findings
      render_report(findings)

      History.new(config.history_log).record(findings, scope: runner.history_scope) if options[:record]
      enforce_baseline(findings) if options[:ci]
    end

    desc "baseline", "Write current findings to the baseline file"
    option :reason, type: :string, desc: "why these findings are accepted (set on new and expired entries)"
    option :expires, type: :string, desc: "YYYY-MM-DD after which `scan --ci` fails on them again " \
                                          "(renews expired entries)"
    option :prune, type: :boolean, default: false,
                   desc: "only drop entries for findings that no longer occur; accept nothing new"
    def baseline
      findings = run
      store = Baseline.new(config.baseline_path)
      console.title("baseline")
      scope = runner.selected_types
      return report_pruned(store.prune(findings, scope: scope)) if options[:prune]

      store.write(findings, reason: options[:reason], expires_on: parse_date(options[:expires]), scope: scope)
      report_written(findings, scope)
    end

    desc "trend", "Append a snapshot and print progress over time"
    def trend
      history = History.new(config.history_log)
      findings = run
      scope = runner.history_scope
      history.record(findings, scope: scope)
      Reporters::Trend.new(history.trend(scope: scope), color: options[:color]).render
    end

    desc "generate-migration TABLE [COLUMN]",
         "Generate one column stage, or a removal migration for an index (--index) or table"
    option :index, type: :string, desc: "name of an index on TABLE to remove instead of a column"
    option :stage, type: :string, enum: %w[ignore drop], desc: "column stage (default: ignore)"
    def generate_migration(table, column = nil)
      path = MigrationGenerator.new(table: table, column: column, index: options[:index],
                                    stage: options[:stage]).call.first
      console.title("generate-migration", table)
      console.ok("created #{path}")
      migration_guidance(table, column)
    rescue ArgumentError, SchemaReaper::Error => e
      console.problem(e.message)
      exit 1
    end

    desc "explain ID", "Show everything known about one finding and the command to act on it"
    def explain(id)
      exit 1 unless Explain.new(run, config: config, console: console).call(id)
    end

    desc "doctor", "Check the database, statistics, runtime log, baseline and alert setup"
    def doctor
      exit 1 unless Doctor.new(config: config, console: console).call
    end

    desc "version", "Print version"
    def version
      say(SchemaReaper::VERSION)
    end

    private

    def migration_guidance(table, column)
      if column && options[:stage] != "drop"
        console.info("Add #{column.inspect} to the model's ignored_columns and deploy.")
        console.info("After verifying production, run schema_reaper generate-migration #{table} #{column} --stage drop")
      elsif options[:index]
        console.info("Runs concurrently except for partitioned indexes, which require a lock.")
      elsif !column
        console.info("Confirm external consumers and take a backup before dropping the table.")
      end
    end

    def config
      @config ||= Config.load(options[:config])
    end

    def runner(min_confidence: nil)
      @runner ||= Runner.new(config: config, only: options[:only], except: options[:except],
                             min_confidence: min_confidence)
    end

    def scan_findings
      Reporters::ScanProgress.new.during(options) do |progress|
        run(min_confidence: options[:min_confidence], &progress)
      end
    end

    def run(min_confidence: nil, &progress)
      runner(min_confidence: min_confidence).run(&progress)
    rescue SchemaReaper::Error => e
      progress&.call(nil, nil)
      console.problem(e.message)
      exit 1
    end

    def render_report(findings)
      if options[:format] == "table"
        Reporters::Table.new(findings, color: options[:color]).render
      else
        SchemaReaper.reporter(options[:format]).new(findings).render
      end
    end

    def console
      @console ||= Reporters::Console.new(color: options[:color])
    end

    def enforce_baseline(findings)
      store = Baseline.new(config.baseline_path)
      warn_expired(store.expired, findings)
      new_ones = store.new_among(findings)
      return if new_ones.empty?

      console.problem(
        "#{new_ones.size} new finding#{"s" unless new_ones.size == 1} since the baseline",
        items: new_ones.map(&:id)
      )
      exit 1
    end
  end
end

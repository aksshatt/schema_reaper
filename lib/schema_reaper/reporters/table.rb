# frozen_string_literal: true

require "io/console"
require "shellwords"
require_relative "ansi"
require_relative "rollup"
require_relative "reclaim"

module SchemaReaper
  module Reporters
    # Human-readable scan results, ordered by severity and then confidence.
    class Table
      SEV_ORDER = { high: 0, medium: 1, low: 2 }.freeze
      TITLES = { dead_column: "Possibly unused column", dead_table: "Possibly unused table",
                 missing_fk_index: "Missing foreign key index", unused_index: "Possibly unused index" }.freeze

      def initialize(findings, io: $stdout, color: nil)
        @findings = findings
        @io = io
        @a = Ansi.new(io: io, enabled: color)
      end

      def render
        @io.puts @a.paint("SCHEMA REAPER", :bold, :cyan), "━━━━━━━━━━━━━"
        return @io.puts("No findings matched this scan.") if @findings.empty?

        groups = @findings.group_by(&:severity).sort_by { |severity, _| SEV_ORDER.fetch(severity, 9) }
        @io.puts scope_text, groups.map { |severity, group| "#{group.size} #{severity}" }.join(" · ")
        summary = Reclaim.summary(@findings)
        @io.puts summary if summary
        groups.each { |entry| render_group(entry.last) }
      end

      private

      def scope_text
        tables = @findings.map(&:table).uniq.size
        "#{@findings.size} finding#{"s" unless @findings.size == 1} across " \
          "#{tables} table#{"s" unless tables == 1}"
      end

      def render_group(group)
        rolled, items = Rollup.partition(group)
        entries = rolled + items.map { |f| [[f.type, f.evidence, f.suggested_fix], [f]] }
        entries.sort_by { |_key, members| [-members.map(&:confidence).max, members.first.id] }
               .each { |key, members| render_entry(key, members) }
      end

      def render_entry(key, members)
        type, evidence, fix = key
        first = members.first
        single = members.one?
        targets = members.map { |f| [f.table, f.target_label].compact.join(".") }.sort
        title = single ? targets.first : "#{members.size} targets"
        @io.puts "", "#{@a.severity(first.severity, first.severity.to_s.upcase)}  #{@a.paint(title, :bold)}"
        render_metadata(type, members)
        row("Targets", targets.join(" · ")) unless single
        row("Evidence", evidence)
        row("Review", fix)
        @io.puts "  Details   schema_reaper explain #{Shellwords.escape(first.id)}" if single
      end

      def render_metadata(type, members)
        name = TITLES.fetch(type) { type.to_s.tr("_", " ").capitalize }
        meta = [name, confidence(members)]
        bytes = members.sum(&:reclaimable_bytes)
        meta << "~#{Bytes.human(bytes)} reclaimable" if bytes.positive? && @findings.size > members.size
        @io.puts "  #{meta.join(" · ")}"
      end

      def confidence(members)
        limits = members.map { |f| (f.confidence * 100).round }.minmax.uniq
        "#{limits.join("–")}% confidence"
      end

      def width
        columns = @io.winsize.last if @io.respond_to?(:winsize) && @io.tty?
        columns.to_i.positive? ? columns : 80
      rescue SystemCallError, IOError
        80
      end

      def row(label, paragraphs)
        indent = " " * 12
        limit = [width - indent.size, 1].max
        prefix = format("  %-10s", label)
        lines = Array(paragraphs).flat_map { |paragraph| wrap(paragraph, limit) }
        lines.each_with_index { |line, i| @io.puts((i.zero? ? prefix : indent) + line) }
      end

      def wrap(paragraph, limit)
        paragraph.split.each_with_object([+""]) do |word, lines|
          lines << +"" if !lines.last.empty? && lines.last.size + word.size + 1 > limit
          lines.last << " " unless lines.last.empty?
          lines.last << word
        end
      end
    end
  end
end

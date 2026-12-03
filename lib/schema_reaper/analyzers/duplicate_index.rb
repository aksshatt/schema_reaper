# frozen_string_literal: true

module SchemaReaper
  module Analyzers
    # An index whose column list is a leading prefix of another index on the
    # same table is redundant (the wider index serves both), and two indexes
    # with identical column lists are redundant with each other.
    class DuplicateIndex < Base
      Registry.register(self)

      def call
        schema.tables.reject { |t| config.ignore_tables.include?(t.name) }
              .flat_map { |t| dupes_in(t) }
      end

      private

      # A partial index only exists for rows matching its WHERE clause and is
      # usually there on purpose (a smaller, faster index for one condition),
      # so it is excluded entirely rather than reasoned about: not a
      # candidate for removal, and not a stand-in for a full index either.
      # Comparing WHERE clauses for implication is out of scope here, and a
      # wrong guess in either direction is a real index gone from production.
      def dupes_in(table)
        candidates = table.indexes.select { |ix| !ix.primary && ix.usable_btree? }
        survivors = []
        candidates.sort_by { |ix| [-ix.columns.size, ix.unique ? 0 : 1, -Array(ix.included).size, ix.name] }
                  .filter_map do |index|
          covering = survivors.find { |ix| ix.covers?(index) && safe_to_drop?(index, against: ix) }
          if covering && !index.protected
            finding_for(table, index, covering)
          else
            survivors << index
            nil
          end
        end
      end

      def finding_for(table, index, covering)
        finding(
          type: :duplicate_index,
          table: table.name,
          index: index.name,
          column: index.columns.join(","),
          severity: :low,
          confidence: 0.8,
          bytes_per_row: 0,
          evidence: [evidence_for(index, covering)],
          suggested_fix: remove_index_fix(table, index)
        )
      end

      # A wider index does not make a narrower prefix unique: unique (a, b)
      # says nothing about whether a alone is unique. So a unique index is
      # only safe to drop in favour of another index that is itself unique on
      # that exact same column list -- never a merely-wider or non-unique one.
      def safe_to_drop?(index, against:)
        !index.unique || (against.unique && against.columns == index.columns &&
          !!index.nulls_not_distinct == !!against.nulls_not_distinct)
      end

      def evidence_for(index, covering)
        relation = covering.columns == index.columns ? "duplicates" : "is a prefix of"
        "#{index.name} (#{index.columns.join(", ")}) #{relation} " \
          "#{covering.name} (#{covering.columns.join(", ")})"
      end
    end
  end
end

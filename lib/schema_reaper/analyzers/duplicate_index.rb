# frozen_string_literal: true

module SchemaReaper
  module Analyzers
    # A btree whose keys are a leading prefix of another btree's on the same
    # table is redundant (the wider index serves both), and two indexes with
    # identical keys and access method are redundant with each other. "Keys"
    # means columns *and* their operator class, collation and sort options:
    # an index on (email text_pattern_ops) is not a duplicate of one on
    # (email), and a GiST index is never a stand-in for a btree.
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
        candidates = table.indexes.select { |ix| !ix.primary && ix.valid != false && !ix.partial? }
        survivors = []
        candidates.sort_by { |ix| survivor_rank(ix) }.filter_map do |index|
          covering = survivors.find { |ix| redundant?(index, against: ix) }
          if covering && !index.protected?
            finding_for(table, index, covering)
          else
            survivors << index
            nil
          end
        end
      end

      # Wider indexes are considered first, so each narrower one is checked
      # against the ones kept so far. Among equals, keep a unique index over a
      # non-unique one -- it enforces a guarantee the others don't -- then the
      # one backing a constraint, since that one cannot be dropped, then a
      # NULLS NOT DISTINCT one, whose guarantee is the stronger. Further ties
      # break by name for a stable, order-independent choice.
      def survivor_rank(index)
        [-index.columns.size, index.unique ? 0 : 1, index.protected? ? 0 : 1,
         index.nulls_not_distinct ? 0 : 1, -Array(index.included).size, index.name]
      end

      # A btree serves any query on a leading prefix of its keys; any other
      # access method is only a stand-in for an exact copy of itself.
      def redundant?(index, against:)
        same = against.access_method == index.access_method && against.keys == index.keys &&
               (Array(index.included) - Array(against.included)).empty?
        (same || against.covers?(index)) && safe_to_drop?(index, against: against)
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
      # the very same keys -- never a merely-wider or non-unique one -- and,
      # if it is NULLS NOT DISTINCT, only for another that is too: dropping
      # it for a plain unique index would let a second NULL in.
      def safe_to_drop?(index, against:)
        return true unless index.unique

        against.unique && against.access_method == index.access_method && against.keys == index.keys &&
          (!index.nulls_not_distinct || against.nulls_not_distinct)
      end

      def evidence_for(index, covering)
        relation = covering.columns == index.columns ? "duplicates" : "is a prefix of"
        "#{index.name} (#{index.columns.join(", ")}) #{relation} " \
          "#{covering.name} (#{covering.columns.join(", ")})"
      end
    end
  end
end

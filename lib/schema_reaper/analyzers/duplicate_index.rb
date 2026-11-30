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
        non_pk = table.indexes.reject { |index| index.primary || index.partial? }
        by_signature = non_pk.group_by { |index| signature(index) }
        non_pk.filter_map { |index| finding_for(table, index, non_pk, by_signature) }
      end

      # An index backing a UNIQUE or EXCLUDE constraint is never offered for
      # removal: DROP INDEX refuses it, so the suggested remove_index would
      # fail, and only dropping the constraint itself could remove it.
      def finding_for(table, index, non_pk, by_signature)
        return if index.constraint_backed?

        covering = covering_for(index, non_pk, by_signature)
        return unless covering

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

      # Two indexes with the same column list have no natural wider/narrower
      # direction, so comparing them pairwise would have each flag the other --
      # applying both suggested fixes would then drop the column pair
      # entirely. Instead, one designated survivor per exact-column group is
      # chosen once; every other member of the group is redundant against it,
      # and the survivor itself is only checked against a genuinely wider
      # prefix elsewhere on the table.
      def covering_for(index, non_pk, by_signature)
        peers = by_signature[signature(index)]
        return prefix_covering_for(index, non_pk) if peers.size == 1

        survivor = survivor_of(peers)
        return survivor if survivor != index && safe_to_drop?(index, against: survivor)

        prefix_covering_for(index, non_pk)
      end

      def signature(index)
        [index.access_method, index.keys]
      end

      # Keep a unique index over a non-unique one -- it enforces a guarantee
      # the others don't -- and among unique ones, the one backing a
      # constraint, since that one cannot be dropped, then a NULLS NOT
      # DISTINCT one, whose guarantee is the stronger. Further ties break by
      # name for a stable, order-independent choice.
      def survivor_of(peers)
        unique_peers = peers.select(&:unique)
        candidates = unique_peers.empty? ? peers : unique_peers
        candidates.min_by do |index|
          [index.constraint_backed? ? 0 : 1, index.nulls_not_distinct ? 0 : 1,
           -Array(index.included_columns).size, index.name]
        end
      end

      def prefix_covering_for(index, non_pk)
        non_pk.find do |o|
          o != index && o.columns.length > index.columns.length && o.covers?(index) &&
            safe_to_drop?(index, against: o)
        end
      end

      # A wider index does not make a narrower prefix unique: unique (a, b)
      # says nothing about whether a alone is unique. So a unique index is
      # only safe to drop in favour of another index that is itself unique on
      # the very same keys -- never a merely-wider or non-unique one -- and,
      # if it is NULLS NOT DISTINCT, only for another that is too: dropping
      # it for a plain unique index would let a second NULL in.
      def safe_to_drop?(index, against:)
        available = against.columns + Array(against.included_columns)
        return false unless (Array(index.included_columns) - available).empty?
        return true unless index.unique

        against.unique && signature(against) == signature(index) &&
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

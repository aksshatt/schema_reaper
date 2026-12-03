# frozen_string_literal: true

require "set"

module SchemaReaper
  module Analyzers
    # A foreign-key column with no index: every parent delete/update scans the
    # child table. This is a repo-health nag, not dead weight.
    #
    # A `*_id` column paired with a `*_type` column is a polymorphic
    # association. Rails never queries the id without the type, so the index
    # that matters is the composite `(type, id)` -- a bare index on the id
    # alone would go unused.
    class MissingFkIndex < Base
      Registry.register(self)

      # How sure we are that the column really is a foreign key:
      #   a declared constraint is proof;
      #   a *_id name plus a table it plausibly points at is good evidence;
      #   a *_id name alone is a guess -- voter_id and upi_id are not foreign
      #   keys, they just end in _id.
      CONSTRAINT_CONFIDENCE = 0.9
      REFERENT_CONFIDENCE = 0.7
      NAME_ONLY_CONFIDENCE = 0.5

      def call
        schema.tables.reject { |t| config.ignore_tables.include?(t.name) }
              .flat_map { |t| missing_in(t) }
      end

      private

      def missing_in(table)
        composite = table.foreign_key_constraints.map(&:columns).uniq.select { |cols| cols.size > 1 }
        singles = table.foreign_key_constraints.map(&:columns).select(&:one?).flatten
        remaining = fk_columns(table) - (composite.flatten - singles)
        composite.filter_map { |cols| missing_composite(table, cols) } + missing_singles(table, remaining)
      end

      def missing_composite(table, cols)
        return if cols.any? { |col| ignored_column?(col) || empty_column?(table, col) }
        return if indexed?(table, cols)

        finding(type: :missing_fk_index, table: table.name, column: cols.join(","), severity: :medium,
                confidence: CONSTRAINT_CONFIDENCE, bytes_per_row: 0,
                evidence: ["declared foreign key (#{cols.join(", ")}) has no covering index"],
                suggested_fix: "add_index #{sym(table.name)}, #{cols.map(&:to_sym).inspect}")
      end

      def missing_singles(table, columns)
        columns.filter_map do |col|
          next if ignored_column?(col)

          type_col = polymorphic_type_for(table, col) unless table.foreign_keys.include?(col)

          next if indexed?(table, [type_col, col].compact)
          next if empty_column?(table, col) # never advise indexing a column with no data

          finding_for(table, col, type_col, declared: table.foreign_keys.include?(col))
        end
      end

      # A foreign-key column that is NULL in every row of a non-empty table:
      # an index would be pointless, and another analyzer already flags it as
      # dead. Leave that finding to speak for the column.
      def empty_column?(table, col)
        return false unless table.row_count.to_i.positive?

        table.column(col)&.always_null? || false
      end

      def finding_for(table, col, type_col, declared:)
        referent = declared ? nil : referent_table(col, table.name)
        confidence = confidence_for(declared, referent)

        finding(
          type: :missing_fk_index,
          table: table.name,
          column: col,
          severity: confidence >= REFERENT_CONFIDENCE ? :medium : :low,
          confidence: confidence,
          bytes_per_row: 0,
          evidence: [evidence_for(col, type_col, declared, referent)],
          suggested_fix: fix_for(table, col, type_col)
        )
      end

      def confidence_for(declared, referent)
        return CONSTRAINT_CONFIDENCE if declared
        return REFERENT_CONFIDENCE if referent

        NAME_ONLY_CONFIDENCE
      end

      def evidence_for(col, type_col, declared, referent)
        subject =
          if type_col
            "#{col} is a polymorphic association with #{type_col} and has no (#{type_col}, #{col}) index"
          else
            "#{col} has no covering index"
          end

        "#{subject} (#{provenance(declared, referent)})"
      end

      def provenance(declared, referent)
        return "declared foreign key constraint" if declared
        return "no FK constraint; named like a reference to `#{referent}`" if referent

        "no FK constraint and no table it plausibly references -- matched on the _id suffix alone"
      end

      def fix_for(table, col, type_col)
        return "add_index #{sym(table.name)}, :#{col}" unless type_col

        "add_index #{sym(table.name)}, %i[#{type_col} #{col}]"
      end

      def fk_columns(table)
        (table.foreign_keys + table.column_names.grep(/_id\z/)).uniq
      end

      # A table the column plausibly points at: account_id -> accounts,
      # company_id -> companies, address_id -> addresses. Absence is the signal
      # that a *_id name is not really a foreign key.
      # A table outside public looks in its own schema first:
      # billing.invoices.account_id -> billing.accounts, then accounts.
      def referent_table(col, from_table)
        return nil unless col.end_with?("_id")

        base = col[0..-4]
        return nil if base.empty?

        candidates = [base, "#{base}s", "#{base}es"]
        candidates << "#{base[0..-2]}ies" if base.end_with?("y")
        ns = from_table.include?(".") ? from_table.split(".").first : nil
        candidates = candidates.map { |c| "#{ns}.#{c}" } + candidates if ns
        candidates.find { |name| table_names.include?(name) }
      end

      def table_names
        @table_names ||= schema.tables.to_set(&:name)
      end

      def indexed?(table, columns)
        table.indexes.any? do |ix|
          next false unless ix.valid != false && !ix.partial?
          next false unless ix.usable_btree? || (ix.access_method == "hash" && columns.one?)

          leading = (ix.key_names || ix.columns).first(columns.size)
          leading.size == columns.size && (columns - leading).empty?
        end
      end

      # The `*_type` column paired with a polymorphic `*_id`, when present.
      def polymorphic_type_for(table, col)
        return nil unless col.end_with?("_id")

        type_col = "#{col[0..-4]}_type"
        table.column_names.include?(type_col) ? type_col : nil
      end
    end
  end
end

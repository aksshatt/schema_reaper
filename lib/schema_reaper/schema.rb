# frozen_string_literal: true

module SchemaReaper
  # Plain-data representation of the database, produced by an introspector.
  # No ActiveRecord objects leak past this boundary.
  Column = Struct.new(
    :name, :sql_type, :null, :default, :bytes,
    :distinct_values, :null_fraction,
    keyword_init: true
  ) do
    # true when every row holds NULL (pg_stats null_frac == 1)
    def always_null?
      null_fraction && null_fraction >= 1.0
    end

    # true when the column holds exactly one distinct non-null value
    def single_value?
      distinct_values == 1
    end
  end

  # partitioned: an index on a partitioned parent (relkind 'I'). PostgreSQL
  # cannot DROP one CONCURRENTLY, so removal advice differs.
  Index = Struct.new(:name, :columns, :unique, :primary, :scans, :partial, :partitioned, :included, :key_names,
                     :access_method, :valid, :protected, :semantics, :nulls_not_distinct, keyword_init: true) do
    def covers?(other)
      length = other.columns.length
      usable_btree? && other.usable_btree? && columns.first(length) == other.columns &&
        Array(semantics).first(length) == Array(other.semantics) &&
        (Array(other.included) - columns - Array(included)).empty?
    end

    def usable_btree?
      valid != false && !partial? && (access_method.nil? || access_method == "btree")
    end

    # A partial index only exists for rows matching its WHERE clause, so it
    # cannot stand in for a full index for rows outside that condition.
    # comparing WHERE clauses for implication is out of scope here, so a
    # partial index is simply never treated as covering another.
    def partial?
      !!partial
    end
  end

  # A declared FOREIGN KEY constraint. columns is in key order; references
  # is the referenced table's display name.
  # behaviour is an opaque signature of referenced key, ON UPDATE/DELETE,
  # MATCH and deferrability: equal only when the constraints act alike.
  ForeignKey = Struct.new(:name, :columns, :references, :behaviour, :validated, keyword_init: true)

  # A column-owned sequence (serial / IDENTITY). max_value is the effective
  # ceiling: the lower of the sequence's own limit and the column type's.
  Sequence = Struct.new(:name, :table, :column, :column_type, :last_value, :max_value,
                        keyword_init: true) do
    def used_fraction
      return 0.0 unless max_value&.positive?

      last_value.to_f / max_value
    end
  end

  Table = Struct.new(
    :name, :columns, :indexes, :primary_key, :foreign_keys, :foreign_key_constraints, :row_count,
    keyword_init: true
  ) do
    # Introspectors (and hand-built test schemas) that predate constraint
    # details leave this nil.
    def foreign_key_constraints
      self[:foreign_key_constraints] || []
    end

    def column_names
      columns.map(&:name)
    end

    def column(name)
      columns.find { |c| c.name == name }
    end

    def index_on(cols)
      indexes.find { |i| i.columns == Array(cols) }
    end

    # primary_key may be a single name or, for a composite key, the ordered
    # list. Array() accepts both so introspectors that still return one name
    # keep working.
    def primary_key_columns
      Array(primary_key)
    end

    def primary_key?(column_name)
      primary_key_columns.include?(column_name)
    end
  end

  DatabaseSchema = Struct.new(:tables, :index_scan_total, :sequences, keyword_init: true) do
    def sequences
      self[:sequences] || []
    end

    def table(name)
      tables.find { |t| t.name == name }
    end

    def index_count
      tables.sum { |t| t.indexes.size }
    end

    # pg_stat counters are cumulative since the last reset, so idx_scan = 0 only
    # means "unused" if the database has served enough traffic for a used index
    # to have registered. A database that has taken real queries scans its
    # indexes far more than once each; below that we are looking at a fresh,
    # restored, or just-reset cluster where every zero is an artifact.
    #
    # nil means the introspector did not report a total -- assume stats are
    # usable rather than silently dropping findings.
    def query_history?
      return true if index_scan_total.nil?

      index_scan_total >= index_count
    end
  end
end

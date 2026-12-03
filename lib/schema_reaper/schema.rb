# frozen_string_literal: true

module SchemaReaper
  # Plain-data representation of the database, produced by an introspector.
  # No ActiveRecord objects leak past this boundary.
  # dependents: database objects that use the column -- views, materialized
  # views, rules, generated columns, `UPDATE OF` triggers, foreign keys that
  # reference it -- as labels such as
  # "view active_users". Dropping the column would fail or cascade into them.
  Column = Struct.new(
    :name, :sql_type, :null, :default, :bytes,
    :distinct_values, :null_fraction, :dependents,
    keyword_init: true
  ) do
    # Introspectors (and hand-built test schemas) that predate dependency
    # tracking leave this nil.
    def dependents
      self[:dependents] || []
    end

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
  # included: INCLUDE payload columns. key_names: key column names (nil for
  # an expression). valid: false for an index a failed CONCURRENTLY build
  # left behind. protected: backs a constraint, replica identity or CLUSTER.
  # constraint: the PRIMARY KEY, UNIQUE or EXCLUDE constraint the index
  # enforces, or a foreign key that depends on it. DROP INDEX refuses such an
  # index -- only dropping the constraint removes it.
  # access_method: btree, gist, gin, hash, brin, ...
  # key_options: per key column, its operator class, collation and
  # DESC / NULLS FIRST options, opaque but comparable.
  # nulls_not_distinct: UNIQUE NULLS NOT DISTINCT (PostgreSQL 15+), which also
  # allows only one NULL -- a stronger guarantee than a plain unique index.
  #
  # Hand-built schemas that predate these leave them nil, which compares
  # equal to nil and is treated as a default, valid btree.
  Index = Struct.new(:name, :columns, :unique, :primary, :scans, :partial, :partitioned, :included, :key_names,
                     :access_method, :valid, :protected, :key_options, :nulls_not_distinct, :constraint,
                     keyword_init: true) do
    # Each key column with its options: two indexes are interchangeable only
    # when these, and the access method, are equal.
    def keys
      options = key_options || []
      columns.each_with_index.map { |column, i| [column, options[i]] }
    end

    # Whether this index can answer every query `other` can: both usable
    # btrees whose keys start with all of other's keys, options included,
    # and holding every column other carries as INCLUDE payload. Only a btree
    # is searchable by a leading prefix of its columns.
    def covers?(other)
      usable_btree? && other.usable_btree? && keys.first(other.columns.length) == other.keys &&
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

    def constraint_backed?
      !!constraint
    end

    # Never offered for removal: DROP INDEX would fail or break a guarantee.
    def protected?
      !!protected || constraint_backed?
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

  # dependents: views, materialized views, rules on other tables and foreign
  # keys from other tables that use this table, as labels such as "view
  # active_users", "rule log_to_t on audit" or "foreign key fk_x on orders".
  # A table one of them uses is not dead, whatever the application code says
  # -- and DROP TABLE would fail, or CASCADE them away.
  Table = Struct.new(
    :name, :columns, :indexes, :primary_key, :foreign_keys, :foreign_key_constraints, :row_count, :dependents,
    keyword_init: true
  ) do
    # Introspectors (and hand-built test schemas) that predate constraint
    # details leave this nil.
    def foreign_key_constraints
      self[:foreign_key_constraints] || []
    end

    def dependents
      self[:dependents] || []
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

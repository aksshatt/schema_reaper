# frozen_string_literal: true

RSpec.describe "index analyzers" do
  def findings(klass, schema, used: [])
    klass.new(context_for(schema: schema, used: used)).call
  end

  describe SchemaReaper::Analyzers::UnusedIndex do
    it "flags a non-unique index with zero scans" do
      schema = fake_schema(
        fake_table("orders", row_count: 10, columns: [{ name: "id" }, { name: "state" }],
                             indexes: [
                               { name: "idx_orders_on_state", columns: %w[state], scans: 0 },
                               { name: "idx_orders_hot", columns: %w[created_at], scans: 4200 }
                             ])
      )
      result = findings(described_class, schema)
      expect(result.map(&:index)).to eq(["idx_orders_on_state"])
    end

    it "never flags an index that backs an EXCLUDE constraint" do
      # Non-unique, so the unique/primary guard does not catch it -- but DROP
      # INDEX refuses it, and it enforces the no-overlap rule even unscanned.
      schema = fake_schema(
        fake_table("bookings", row_count: 10, columns: [{ name: "id" }, { name: "period" }],
                               indexes: [
                                 { name: "bookings_period_excl", columns: %w[period], scans: 0,
                                   constraint: "bookings_period_excl" },
                                 { name: "idx_bookings_hot", columns: %w[id], scans: 4200 }
                               ])
      )
      expect(findings(described_class, schema)).to be_empty
    end

    it "ignores indexes when no scan stats are present" do
      schema = fake_schema(
        fake_table("orders", columns: [{ name: "id" }],
                             indexes: [{ name: "idx", columns: %w[x], scans: nil }])
      )
      expect(findings(described_class, schema)).to be_empty
    end

    it "reports nothing when the database has no query history" do
      schema = fake_schema(
        fake_table("orders", row_count: 10, columns: [{ name: "id" }],
                             indexes: [
                               { name: "idx_a", columns: %w[a], scans: 0 },
                               { name: "idx_b", columns: %w[b], scans: 0 }
                             ]),
        index_scan_total: 1
      )
      expect(findings(described_class, schema)).to be_empty
    end

    it "still reports once the database has served queries" do
      schema = fake_schema(
        fake_table("orders", row_count: 10, columns: [{ name: "id" }],
                             indexes: [
                               { name: "idx_cold", columns: %w[a], scans: 0 },
                               { name: "idx_hot", columns: %w[b], scans: 9000 }
                             ]),
        index_scan_total: 9000
      )
      expect(findings(described_class, schema).map(&:index)).to eq(["idx_cold"])
    end
  end

  describe SchemaReaper::Analyzers::DuplicateIndex do
    it "flags an index that is a prefix of a wider one" do
      schema = fake_schema(
        fake_table("events", columns: [{ name: "id" }],
                             indexes: [
                               { name: "idx_a", columns: %w[account_id] },
                               { name: "idx_ab", columns: %w[account_id created_at] }
                             ])
      )
      expect(findings(described_class, schema).map(&:index)).to eq(["idx_a"])
    end

    it "does not flag an index matching a non-leading column of a wider one" do
      schema = fake_schema(
        fake_table("events", columns: [{ name: "id" }],
                             indexes: [
                               { name: "idx_created_at", columns: %w[created_at] },
                               { name: "idx_account_created", columns: %w[account_id created_at] }
                             ])
      )
      expect(findings(described_class, schema)).to be_empty
    end

    it "flags a wider covering index even when the covering index is itself unique" do
      # A unique composite index still serves prefix lookups on its leading
      # columns, same as a non-unique one would -- the old code required the
      # covering index to be non-unique, which missed this.
      schema = fake_schema(
        fake_table("memberships", columns: [{ name: "id" }],
                                  indexes: [
                                    { name: "idx_a_only", columns: %w[a] },
                                    { name: "idx_a_b_unique", columns: %w[a b], unique: true }
                                  ])
      )
      expect(findings(described_class, schema).map(&:index)).to eq(["idx_a_only"])
    end

    it "does not flag a unique index just because a wider non-unique index covers its columns" do
      # unique(a, b) does not make a unique on its own; dropping a unique
      # index on :a in favour of a wider non-unique one removes a data
      # integrity guarantee the wider index cannot itself provide.
      schema = fake_schema(
        fake_table("users", columns: [{ name: "id" }],
                            indexes: [
                              { name: "index_users_on_email", columns: %w[email], unique: true },
                              { name: "index_users_on_email_and_created_at", columns: %w[email created_at] }
                            ])
      )
      expect(findings(described_class, schema)).to be_empty
    end

    describe "two indexes with identical column lists" do
      it "flags the non-unique one and keeps the unique one" do
        schema = fake_schema(
          fake_table("activities", columns: [{ name: "id" }],
                                   indexes: [
                                     { name: "index_activities_on_recordable", columns: %w[type id] },
                                     { name: "index_activities_on_recordable_unique", columns: %w[type id],
                                       unique: true }
                                   ])
        )
        result = findings(described_class, schema)
        expect(result.map(&:index)).to eq(["index_activities_on_recordable"])
        expect(result.first.evidence.first).to include("duplicates")
      end

      it "keeps the index backing a UNIQUE constraint and flags the plain unique index" do
        # By name alone the constraint's index would be the one flagged, and
        # its remove_index fails: only dropping the constraint can remove it.
        schema = fake_schema(
          fake_table("users", columns: [{ name: "id" }],
                              indexes: [
                                { name: "index_users_on_email", columns: %w[email], unique: true },
                                { name: "users_email_key", columns: %w[email], unique: true,
                                  constraint: "users_email_key" }
                              ])
        )
        expect(findings(described_class, schema).map(&:index)).to eq(["index_users_on_email"])
      end

      it "flags exactly one when neither is unique, never both" do
        # Comparing them pairwise with no tie-break would have each flag the
        # other -- applying both suggested fixes would drop the column pair
        # entirely. A deterministic survivor prevents that.
        schema = fake_schema(
          fake_table("t", columns: [{ name: "id" }],
                          indexes: [
                            { name: "idx_b_first", columns: %w[a b] },
                            { name: "idx_a_first", columns: %w[a b] }
                          ])
        )
        expect(findings(described_class, schema).map(&:index)).to eq(["idx_b_first"])
      end
    end

    it "never offers a constraint-backed index for removal, even as a prefix of a wider one" do
      schema = fake_schema(
        fake_table("bookings", columns: [{ name: "id" }],
                               indexes: [
                                 { name: "bookings_room_excl", columns: %w[room_id], constraint: "bookings_room_excl" },
                                 { name: "idx_room_period", columns: %w[room_id period] }
                               ])
      )
      expect(findings(described_class, schema)).to be_empty
    end

    describe "NULLS NOT DISTINCT" do
      # It also allows only one NULL. Dropping it for a plain unique index on
      # the same column would let a second NULL in.
      def nulls_case(nnd_name, plain_name, plain_constraint: nil)
        fake_schema(
          fake_table("accounts", columns: [{ name: "id" }],
                                 indexes: [
                                   { name: nnd_name, columns: %w[code], unique: true, nulls_not_distinct: true },
                                   { name: plain_name, columns: %w[code], unique: true,
                                     constraint: plain_constraint }
                                 ])
        )
      end

      it "flags the plain unique index and keeps the NULLS NOT DISTINCT one, whichever sorts first" do
        expect(findings(described_class, nulls_case("a_nnd", "z_plain")).map(&:index)).to eq(["z_plain"])
        expect(findings(described_class, nulls_case("z_nnd", "a_plain")).map(&:index)).to eq(["a_plain"])
      end

      it "flags neither when the plain one backs a constraint" do
        # The constraint's index can't be dropped, and the NULLS NOT DISTINCT
        # one is not safe to drop against it.
        schema = nulls_case("z_nnd", "a_plain_key", plain_constraint: "a_plain_key")
        expect(findings(described_class, schema)).to be_empty
      end
    end

    describe "indexes on the same columns that are not interchangeable" do
      def pair(first, second)
        fake_schema(fake_table("t", columns: [{ name: "id" }], indexes: [first, second]))
      end

      it "never treats a GiST index as a stand-in for a btree" do
        # A btree on a range column gives sorted output; the GiST index behind
        # an EXCLUDE constraint does not.
        schema = pair(
          { name: "t_period_excl", columns: %w[period], access_method: "gist", constraint: "t_period_excl" },
          { name: "idx_t_period", columns: %w[period], access_method: "btree" }
        )
        expect(findings(described_class, schema)).to be_empty
      end

      it "keeps indexes whose operator class differs" do
        # text_pattern_ops serves LIKE 'abc%'; the default opclass does not.
        schema = pair(
          { name: "idx_email", columns: %w[email], key_options: ["text_ops default 0"] },
          { name: "idx_email_pattern", columns: %w[email], key_options: ["text_pattern_ops default 0"] }
        )
        expect(findings(described_class, schema)).to be_empty
      end

      it "keeps an index whose sort direction differs on a wider key" do
        schema = pair(
          { name: "idx_a_b", columns: %w[a b], key_options: ["int4_ops 0", "int4_ops 0"] },
          { name: "idx_a_b_desc", columns: %w[a b], key_options: ["int4_ops 0", "int4_ops 3"] }
        )
        expect(findings(described_class, schema)).to be_empty
      end

      it "still flags an exact duplicate whose options all match" do
        schema = pair(
          { name: "idx_one", columns: %w[a], access_method: "gist", key_options: ["range_ops 0"] },
          { name: "idx_two", columns: %w[a], access_method: "gist", key_options: ["range_ops 0"] }
        )
        expect(findings(described_class, schema).map(&:index)).to eq(["idx_two"])
      end

      it "only treats a btree as covering its leading prefix" do
        schema = pair(
          { name: "gist_a", columns: %w[a], access_method: "gist" },
          { name: "gist_a_b", columns: %w[a b], access_method: "gist" }
        )
        expect(findings(described_class, schema)).to be_empty
      end
    end

    describe "a partial index" do
      it "is never treated as covering another index" do
        # A conditional unique index (e.g. `unique: true, where: "active"`)
        # only guarantees uniqueness for matching rows; a full index on the
        # same columns still has real work to do outside that condition.
        schema = fake_schema(
          fake_table("cohorts", columns: [{ name: "id" }],
                                indexes: [
                                  { name: "index_cohorts_on_status", columns: %w[status] },
                                  { name: "index_cohorts_on_one_open_at_a_time", columns: %w[status],
                                    unique: true, partial: true }
                                ])
        )
        expect(findings(described_class, schema)).to be_empty
      end

      it "is never itself flagged as redundant" do
        schema = fake_schema(
          fake_table("notifications", columns: [{ name: "id" }],
                                      indexes: [
                                        { name: "idx_partial", columns: %w[user_id created_at], partial: true },
                                        { name: "idx_full", columns: %w[user_id created_at] }
                                      ])
        )
        expect(findings(described_class, schema)).to be_empty
      end
    end
  end

  describe SchemaReaper::Analyzers::MissingFkIndex do
    it "flags an unindexed *_id column" do
      schema = fake_schema(
        fake_table("comments", foreign_keys: %w[post_id],
                               columns: [{ name: "id" }, { name: "post_id" }, { name: "user_id" }],
                               indexes: [{ name: "idx_comments_on_post_id", columns: %w[post_id] }])
      )
      expect(findings(described_class, schema).map(&:column)).to eq(["user_id"])
    end

    it "accepts a composite (type, id) index for a polymorphic association" do
      schema = fake_schema(
        fake_table("comments",
                   columns: [{ name: "id" }, { name: "commentable_type" }, { name: "commentable_id" }],
                   indexes: [{ name: "idx_on_commentable", columns: %w[commentable_type commentable_id] }])
      )
      expect(findings(described_class, schema)).to be_empty
    end

    it "accepts a composite index with trailing columns after the pair" do
      schema = fake_schema(
        fake_table("audits",
                   columns: [{ name: "id" }, { name: "auditable_type" }, { name: "auditable_id" },
                             { name: "version" }],
                   indexes: [{ name: "auditable_index",
                               columns: %w[auditable_type auditable_id version] }])
      )
      expect(findings(described_class, schema)).to be_empty
    end

    it "suggests the composite index when a polymorphic association is unindexed" do
      schema = fake_schema(
        fake_table("comments",
                   columns: [{ name: "id" }, { name: "commentable_type" }, { name: "commentable_id" }])
      )
      result = findings(described_class, schema)

      expect(result.map(&:column)).to eq(["commentable_id"])
      expect(result.first.suggested_fix).to eq("add_index :comments, %i[commentable_type commentable_id]")
    end

    it "does not accept an index on the type alone as covering a polymorphic pair" do
      schema = fake_schema(
        fake_table("comments",
                   columns: [{ name: "id" }, { name: "commentable_type" }, { name: "commentable_id" }],
                   indexes: [{ name: "idx_type_only", columns: %w[commentable_type] }])
      )
      expect(findings(described_class, schema).map(&:column)).to eq(["commentable_id"])
    end

    it "does not accept a bare index on the id alone as covering a polymorphic pair" do
      schema = fake_schema(
        fake_table("comments",
                   columns: [{ name: "id" }, { name: "commentable_type" }, { name: "commentable_id" }],
                   indexes: [{ name: "idx_id_only", columns: %w[commentable_id] }])
      )
      expect(findings(described_class, schema).map(&:column)).to eq(["commentable_id"])
    end

    it "does not advise indexing a foreign-key column that is NULL in every row" do
      schema = fake_schema(
        fake_table("categories", row_count: 4000, columns: [
                     { name: "id" },
                     { name: "parent_id", null: true, null_fraction: 1.0 }
                   ])
      )
      expect(findings(described_class, schema)).to be_empty
    end

    it "still flags an unindexed foreign key that holds data" do
      schema = fake_schema(
        fake_table("categories", row_count: 4000, columns: [
                     { name: "id" },
                     { name: "parent_id", null: true, null_fraction: 0.2 }
                   ])
      )
      expect(findings(described_class, schema).map(&:column)).to eq(["parent_id"])
    end

    describe "confidence tiers" do
      def tier(col, tables)
        schema = fake_schema(*tables)
        findings(SchemaReaper::Analyzers::MissingFkIndex, schema).find { |f| f.column == col }
      end

      it "is highest for a declared foreign key constraint" do
        f = tier("post_id", [
                   fake_table("comments", foreign_keys: %w[post_id],
                                          columns: [{ name: "id" }, { name: "post_id" }]),
                   fake_table("posts", columns: [{ name: "id" }])
                 ])
        expect(f.confidence).to eq(described_class::CONSTRAINT_CONFIDENCE)
        expect(f.evidence.first).to include("declared foreign key constraint")
      end

      it "is middling for a *_id name with a table it plausibly references" do
        f = tier("account_id", [
                   fake_table("events", columns: [{ name: "id" }, { name: "account_id" }]),
                   fake_table("accounts", columns: [{ name: "id" }])
                 ])
        expect(f.confidence).to eq(described_class::REFERENT_CONFIDENCE)
        expect(f.evidence.first).to include("named like a reference to `accounts`")
      end

      it "is lowest for a *_id name with nothing to reference" do
        f = tier("voter_id", [
                   fake_table("profiles", columns: [{ name: "id" }, { name: "voter_id" }])
                 ])
        expect(f.confidence).to eq(described_class::NAME_ONLY_CONFIDENCE)
        expect(f.severity).to eq(:low)
        expect(f.evidence.first).to include("matched on the _id suffix alone")
      end

      it "pluralises a -y stem when looking for the referent" do
        f = tier("company_id", [
                   fake_table("contacts", columns: [{ name: "id" }, { name: "company_id" }]),
                   fake_table("companies", columns: [{ name: "id" }])
                 ])
        expect(f.confidence).to eq(described_class::REFERENT_CONFIDENCE)
      end

      it "keeps a declared constraint at full confidence with no referent table" do
        f = tier("manager_id", [
                   fake_table("staff", foreign_keys: %w[manager_id],
                                       columns: [{ name: "id" }, { name: "manager_id" }])
                 ])
        expect(f.confidence).to eq(described_class::CONSTRAINT_CONFIDENCE)
      end
    end
  end
end

# frozen_string_literal: true

require "fileutils"

module SchemaReaper
  # Generates one migration per invocation so a normal deploy cannot apply both column stages.
  class MigrationGenerator
    def initialize(table:, column: nil, index: nil, dir: "db/migrate", stage: nil)
      raise ArgumentError, "pass column: or index:, not both" if column && index
      raise ArgumentError, "stage requires a column" if stage && !column
      raise ArgumentError, "stage must be ignore or drop" unless [nil, "ignore", "drop"].include?(stage&.to_s)

      @stage = stage&.to_s
      @table = table
      @column = column
      @index = index
      @dir = dir
    end

    def call
      FileUtils.mkdir_p(@dir)
      return [drop_index] if @index
      return [drop_table] unless @column

      [@stage == "drop" ? stage_two : stage_one]
    end

    private

    # CREATE/DROP INDEX CONCURRENTLY cannot run inside a transaction, hence
    # disable_ddl_transaction!. A partitioned index can't be dropped
    # concurrently at all, and the generator never sees the database, so the
    # migration checks pg_class itself when it runs. The down raises rather
    # than guessing at the index's definition; recreate it from db/schema.rb.
    def drop_index
      down_msg = "recreate #{@index} on :#{@table} from db/schema.rb if you need it back"
      slug = migration_slug("remove", @index)
      write slug, <<~RUBY
        # frozen_string_literal: true

        # Removes #{@index.dump} concurrently, so writes to #{@table.dump} are not
        # blocked, unless it is a partitioned index, which PostgreSQL can only
        # drop with a lock on the table and every partition.
        class #{class_name(slug)} < ActiveRecord::Migration[#{migration_version}]
          disable_ddl_transaction!

          def up
            if partitioned_index?
              say #{"Partitioned index #{@index}: dropping it without CONCURRENTLY (locks #{@table})".inspect}
              remove_index #{@table.to_sym.inspect}, name: #{@index.to_sym.inspect}, if_exists: true
            else
              remove_index #{@table.to_sym.inspect}, name: #{@index.to_sym.inspect}, algorithm: :concurrently, if_exists: true
            end
          end

          def down
            raise ActiveRecord::IrreversibleMigration, #{down_msg.inspect}
          end

          #{partitioned_check}
        end
      RUBY
    end

    # The generated migration's private helper, indented to sit inside the
    # class body (the first line lands where the template places it).
    def partitioned_check
      [
        "private",
        "",
        "def partitioned_index?",
        "  select_value(<<~SQL) == \"I\"",
        "    SELECT relkind FROM pg_class WHERE oid = to_regclass(\#{connection.quote(#{qualified_index.inspect})})",
        "  SQL",
        "end"
      ].map.with_index { |line, i| i.zero? || line.empty? ? line : "  #{line}" }.join("\n")
    end

    # An index lives in its table's schema; qualify it so to_regclass doesn't
    # depend on search_path.
    def qualified_index
      @table.include?(".") ? "#{@table.split(".").first}.#{@index}" : @index
    end

    def drop_table
      down_msg = "#{@table} and its rows are gone; restore from a backup if you need them back"
      slug = migration_slug("drop", @table)
      write slug, <<~RUBY
        # frozen_string_literal: true

        # Drops #{@table.dump} and every row in it. Run only after confirming no
        # external consumer (reports, ETL, other services) reads it, and with
        # a backup taken. Remove its model, if any, in the same deploy.
        class #{class_name(slug)} < ActiveRecord::Migration[#{migration_version}]
          def up
            drop_table #{@table.to_sym.inspect}
          end

          def down
            raise ActiveRecord::IrreversibleMigration, #{down_msg.inspect}
          end
        end
      RUBY
    end

    def stage_one
      note = "Add `self.ignored_columns += #{[@column].inspect}` to the #{model} model, " \
             "then deploy STEP 2 after a soak period."
      slug = migration_slug("ignore", @table, @column)
      write slug, <<~RUBY
        # frozen_string_literal: true

        # STEP 1 of 2. Add the ignored_columns setting to the model and deploy it with this reminder.
        class #{class_name(slug)} < ActiveRecord::Migration[#{migration_version}]
          def up
            say #{note.inspect}
          end

          def down
          end
        end
      RUBY
    end

    def stage_two
      down_msg = "recreate :#{@column} on :#{@table} manually if you need it back"
      slug = migration_slug("drop", @table, @column)
      write slug, <<~RUBY
        # frozen_string_literal: true

        # STEP 2 of 2. Run only after STEP 1 has been deployed and verified in
        # production (nothing reads the column, no errors).
        class #{class_name(slug)} < ActiveRecord::Migration[#{migration_version}]
          def up
            remove_column #{@table.to_sym.inspect}, #{@column.to_sym.inspect}
          end

          def down
            raise ActiveRecord::IrreversibleMigration, #{down_msg.inspect}
          end
        end
      RUBY
    end

    def write(slug, body)
      File.open(@dir) do |directory|
        directory.flock(File::LOCK_EX)
        existing = Dir.children(@dir).grep(/\A\d+_.*\.rb\z/)
        raise Error, "migration already exists for #{slug}" if existing.any? { |f| f.sub(/\A\d+_/, "") == "#{slug}.rb" }

        version = [Time.now.utc.strftime("%Y%m%d%H%M%S").to_i, existing.map(&:to_i).max.to_i + 1].max
        path = File.join(@dir, "#{version}_#{slug}.rb")
        File.open(path, "wx") { |file| file.write(body) }
        path
      end
    end

    def migration_slug(action, *names)
      parts = names.map do |name|
        name.match?(/\A[a-z][a-z0-9_.]*\z/) ? name.tr(".", "_") : "identifier_#{name.unpack1("H*")}"
      end
      ([action] + parts).join("_")
    end

    def class_name(slug)
      return ActiveSupport::Inflector.camelize(slug) if defined?(ActiveSupport::Inflector)

      slug.split("_").map(&:capitalize).join
    end

    # Match the host app's Rails minor version when ActiveRecord is loaded,
    # otherwise a sane recent default the developer can edit.
    def migration_version
      version = Gem.loaded_specs["activerecord"]&.version
      version ? version.segments.first(2).join(".") : "7.1"
    end

    def model
      class_name(Inflect.singularize(@table.split(".").last))
    end
  end
end

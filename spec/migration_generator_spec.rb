# frozen_string_literal: true

require "tmpdir"
require "active_record"
require "active_record/migration"

RSpec.describe SchemaReaper::MigrationGenerator do
  def migrations_in(dir)
    # Newer Rails defaults these collaborators from a connection pool. File
    # discovery and class loading use neither one.
    context = ActiveRecord::MigrationContext
    args = [dir, Object.new]
    args << Object.new if context.method_defined?(:internal_metadata)
    context.new(*args).migrations
  end

  it "loads each column stage through Rails in separate invocations" do
    Dir.mktmpdir do |dir|
      args = { table: "billing.users", column: "legacy_api_token", dir: dir }
      ignore = described_class.new(**args).call.fetch(0)
      expect(Dir.children(dir)).to eq([File.basename(ignore)])
      expect(File.read(ignore)).to include("ignored_columns")
      drop = described_class.new(**args, stage: :drop).call.fetch(0)
      expect(File.read(drop)).to include('remove_column :"billing.users", :legacy_api_token')

      migrations = migrations_in(dir)
      expect(migrations.map(&:version).uniq.size).to eq(2)
      names = migrations.map { |m| m.send(:migration).class.name }
      expect(names).to eq(%w[IgnoreBillingUsersLegacyApiToken DropBillingUsersLegacyApiToken])
    end
  end

  it "targets the loaded ActiveRecord minor version" do
    Dir.mktmpdir do |dir|
      path = described_class.new(table: "posts", column: "old", dir: dir).call.first
      expected = ActiveRecord::VERSION::STRING.split(".").first(2).join(".")
      expect(File.read(path)).to include("ActiveRecord::Migration[#{expected}]")
    end
  end

  it "singularizes an irregular plural table name in the model reference" do
    Dir.mktmpdir do |dir|
      path = described_class.new(table: "addresses", column: "old", dir: dir).call.first
      expect(File.read(path)).to include("Address model")
      expect(File.read(path)).not_to include("Addresse model")
    end
  end

  describe "index removal" do
    it "writes one concurrent, transaction-free remove_index migration" do
      Dir.mktmpdir do |dir|
        paths = described_class.new(table: "users", index: "index_users_on_email", dir: dir).call
        src = File.read(paths.first)

        expect(paths.size).to eq(1)
        expect(migrations_in(dir).first.send(:migration).class.name).to eq("RemoveIndexUsersOnEmail")
        expect(RubyVM::InstructionSequence.compile(src)).to be_a(RubyVM::InstructionSequence)
        expect(src).to include("disable_ddl_transaction!")
        expect(src).to include("remove_index :users, name: :index_users_on_email, algorithm: :concurrently")
      end
    end
  end

  describe "table removal" do
    it "writes one irreversible drop_table migration, quoting a schema-qualified name" do
      Dir.mktmpdir do |dir|
        path = described_class.new(table: "billing.invoices", dir: dir).call.first
        src = File.read(path)

        expect(File.basename(path)).to end_with("_drop_billing_invoices.rb")
        expect(RubyVM::InstructionSequence.compile(src)).to be_a(RubyVM::InstructionSequence)
        expect(src).to include('drop_table :"billing.invoices"')
        expect(migrations_in(dir).first.send(:migration).class.name)
          .to eq("DropBillingInvoices")
        expect(src).to include("ActiveRecord::IrreversibleMigration")
      end
    end
  end

  it "refuses both a column and an index" do
    expect { described_class.new(table: "users", column: "a", index: "b") }.to raise_error(ArgumentError)
  end
end

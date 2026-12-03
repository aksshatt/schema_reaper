# frozen_string_literal: true

RSpec.describe "Runner finding de-duplication" do
  let(:config) do
    SchemaReaper::Config.new(
      SchemaReaper::Config::DEFAULTS.merge(
        "scan_paths" => [], "view_globs" => [], "gem_awareness" => false
      )
    )
  end

  let(:schema) do
    fake_schema(
      fake_table("legacy_events", row_count: 0, primary_key: "id", columns: [
                   { name: "id" }, { name: "payload", null: true }, { name: "kind", null: true }
                 ])
    )
  end

  let(:introspector) do
    Struct.new(:s) do
      def call
        s
      end
    end.new(schema)
  end

  it "preserves sequence health on an unreferenced table at both confidence thresholds" do
    schema.tables.first.row_count = 500
    schema.sequences = [SchemaReaper::Sequence.new(table: "legacy_events", column: "id",
                                                   column_type: "integer", last_value: 95, max_value: 100)]
    [0.0, 0.8].each do |threshold|
      findings = SchemaReaper::Runner.new(config: config, introspector: introspector, min_confidence: threshold).run
      expect(findings.map(&:type)).to include(:sequence_exhaustion)
    end
  end

  it "collapses column findings into the table finding when the table is dead" do
    findings = SchemaReaper::Runner.new(
      config: config, introspector: introspector, runtime: SchemaReaper::Runtime::Report.empty
    ).run

    expect(findings.map(&:type).uniq).to eq([:dead_table])
    expect(findings.size).to eq(1)
  end
end

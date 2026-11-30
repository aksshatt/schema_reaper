# frozen_string_literal: true

require "stringio"

RSpec.describe SchemaReaper::Reporters::Table do
  def finding(**over)
    SchemaReaper::Finding.new(
      { type: :dead_column, table: "users", column: "legacy", index: nil,
        severity: :high, confidence: 0.85, bytes_per_row: 8, reclaimable_bytes: 8000,
        evidence: ["nothing references it", "table holds ~1000 row(s)"],
        suggested_fix: "remove_column :users, :legacy" }.merge(over)
    )
  end

  def render(list, **opts)
    io = StringIO.new
    described_class.new(list, io: io, color: false, **opts).render
    io.string
  end

  it "shows a clean-state line when there are no findings" do
    expect(render([])).to include("No findings matched this scan.")
  end

  it "prints a summary header with count and reclaimable total" do
    out = render([finding])
    expect(out).to include("SCHEMA REAPER", "1 finding", "7.8 KB reclaimable")
  end

  it "identifies each target by table and column" do
    out = render([finding(table: "users"), finding(table: "orders", column: "x")])
    expect(out).to include("HIGH  users.legacy")
    expect(out).to include("HIGH  orders.x")
  end

  it "labels confidence, severity and the suggested action" do
    out = render([finding(confidence: 0.6)])
    expect(out).to include("60% confidence", "HIGH", "Review    remove_column :users, :legacy")
  end

  it "aligns each piece of evidence on a separate line" do
    expect(render([finding])).to include("nothing references it\n            table holds ~1000 row(s)")
  end

  it "emits no ANSI escapes when colour is disabled" do
    expect(render([finding])).not_to include("\e[")
  end

  it "summarizes severity once and puts high severity first" do
    out = render([finding(severity: :high), finding(severity: :low, column: "b", type: :unused_index)])
    expect(out).to include("1 high · 1 low")
    expect(out.index("HIGH  users.legacy")).to be < out.index("LOW  users.b")
  end

  it "omits the trailing byte column on a finding that reclaims nothing" do
    out = render([finding(reclaimable_bytes: 0, bytes_per_row: 0)])
    finding_line = out.lines.find { |l| l.include?("Possibly unused column") }
    expect(finding_line).not_to match(/B\s*$/)
  end

  it "names the finding types and how many tables are affected" do
    out = render([finding(table: "users"), finding(table: "orders", type: :missing_fk_index)])
    expect(out).to include("2 findings across 2 tables")
    expect(out).to include("Possibly unused column", "Missing foreign key index")
  end

  it "reports the reclaim total when the row count is known" do
    expect(render([finding])).to include("7.8 KB reclaimable")
  end

  it "says the estimate is unavailable when the row count is unknown" do
    out = render([finding(reclaimable_bytes: nil, bytes_per_row: 8)])
    expect(out).to include("reclaim estimate unavailable", "run ANALYZE")
  end

  it "stays quiet about reclaim when the tables are known to be empty" do
    out = render([finding(reclaimable_bytes: 0, bytes_per_row: 8)])
    expect(out).not_to include("reclaim estimate unavailable")
    expect(out).not_to include("0.0 B reclaimable")
  end

  it "stays quiet about reclaim for findings that free no disk" do
    out = render([finding(type: :missing_fk_index, bytes_per_row: 0, reclaimable_bytes: 0)])
    expect(out).not_to include("reclaimable")
    expect(out).not_to include("ANALYZE")
  end

  it "rolls repeated findings into one entry listing their targets" do
    list = %w[a b c d].map do |t|
      finding(type: :missing_fk_index, table: "#{t}_table", column: "#{t}_id",
              bytes_per_row: 0, reclaimable_bytes: 0,
              evidence: ["#{t}_id has no covering index"],
              suggested_fix: "add_index :#{t}_table, :#{t}_id")
    end
    out = render(list)

    expect(out).to include("4 targets")
    expect(out).to include("<column> has no covering index")
    expect(out).to include("Review    add_index :<table>, :<column>")
    expect(out).to include("a_table.a_id", "d_table.d_id")
    expect(out.scan("has no covering index").size).to eq(1)
  end

  it "orders individual and rolled-up findings by severity and shows the confidence range" do
    repeated = %w[a b c d].map.with_index do |table, i|
      finding(table: table, severity: :low, confidence: 0.6 + (i * 0.1))
    end
    out = render(repeated + [finding(confidence: 0.5)])
    expect(out.index("HIGH  users.legacy")).to be < out.index("LOW  4 targets")
    expect(out).to include("60–90% confidence", "schema_reaper explain dead_column/users/legacy")
  end

  it "still spells out findings that are not repeated" do
    out = render([finding(table: "users"), finding(table: "orders", column: "x")])
    expect(out).to include("HIGH  users.legacy")
    expect(out).to include("HIGH  orders.x")
    expect(out).not_to include("targets")
  end
end

RSpec.describe SchemaReaper::Reporters::Ansi do
  it "is disabled for a non-tty io" do
    expect(described_class.new(io: StringIO.new).on?).to be(false)
  end

  it "honours an explicit enable flag and wraps text in codes" do
    a = described_class.new(io: StringIO.new, enabled: true)
    expect(a.paint("x", :bold)).to eq("\e[1mx\e[0m")
  end

  it "returns text unchanged when disabled" do
    a = described_class.new(io: StringIO.new, enabled: false)
    expect(a.paint("x", :bold, :red)).to eq("x")
  end

  it "builds a five-cell confidence bar" do
    a = described_class.new(io: StringIO.new, enabled: false)
    expect(a.confidence_bar(0.6, :low)).to eq("███░░")
    expect(a.confidence_bar(1.0, :high)).to eq("█████")
    expect(a.confidence_bar(0.0, :low)).to eq("░░░░░")
  end
end

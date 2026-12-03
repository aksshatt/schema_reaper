# frozen_string_literal: true

require "schema_reaper/cli"
require "stringio"
require "tmpdir"

RSpec.describe SchemaReaper::CLI do
  %w[json sarif].each do |format|
    it "keeps #{format} parseable when a baseline entry expires" do
      Dir.mktmpdir do |dir|
        baseline = File.join(dir, "baseline.json")
        config = File.join(dir, "config.yml")
        File.write(config, { "baseline" => baseline }.to_yaml)
        finding = SchemaReaper::Finding.new(type: :dead_column, table: "posts", column: "old", evidence: [])
        SchemaReaper::Baseline.new(baseline).write([finding], expires_on: Date.today - 1)
        allow_any_instance_of(SchemaReaper::Runner).to receive(:run).and_return([finding])
        out = StringIO.new
        err = StringIO.new
        original = [$stdout, $stderr]
        begin
          $stdout = out
          $stderr = err
          expect { described_class.start(["scan", "--ci", "--format", format, "--config", config]) }
            .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        ensure
          $stdout, $stderr = original
        end
        expect(JSON.parse(out.string)).to have_key(format == "json" ? "findings" : "runs")
        expect(err.string).to include(finding.id, "expired")
      end
    end
  end
end

# frozen_string_literal: true

module SchemaReaper
  module Reporters
    # Redraws one status line as the scan advances through its three stages.
    class ScanProgress
      def during(options)
        active = options[:format] == "table" && !options[:ci] && enabled?(options[:color])
        callback = method(:update) if active
        yield callback
      ensure
        clear
      end

      private

      def enabled?(color)
        $stdout.tty? && $stderr.tty? && ENV["TERM"] != "dumb" && !ENV["CI"] &&
          Ansi.new(io: $stderr, enabled: color).on?
      end

      def update(step, message)
        clear
        return unless step

        @visible = true
        $stderr.print("●" * step, "○" * (3 - step), "  ", message, "\r")
        $stderr.flush
      end

      def clear
        return unless @visible

        $stderr.print("\r\e[2K")
        @visible = false
      end
    end
  end
end

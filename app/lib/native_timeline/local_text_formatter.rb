# frozen_string_literal: true

module NativeTimeline
  class LocalTextFormatter < TextFormatter
    # With protocol-less URLs disabled, every extracted URL has a colon.
    # Mentions and hashtags start with an ASCII or fullwidth sign.
    ENTITY_SIGNS = /[:@＠#＃]/

    def to_s
      return super if options[:quoted_status] || !text.instance_of?(String) || !text.valid_encoding? || ENTITY_SIGNS.match?(text)
      return ''.html_safe if text.blank? # rubocop:disable Rails/OutputSafety

      escaped = ERB::Util.html_escape(text)
      return escaped unless options[:multiline]

      if text.include?("\n") || text.include?("\r")
        simple_format(escaped, {}, sanitize: false).delete("\n").html_safe # rubocop:disable Rails/OutputSafety
      else
        "<p>#{escaped}</p>".html_safe # rubocop:disable Rails/OutputSafety
      end
    end
  end
end

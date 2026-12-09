# frozen_string_literal: true

class REST::QuoteSerializer < REST::BaseQuoteSerializer
  has_one :quoted_status, serializer: REST::ShallowStatusSerializer

  def quoted_status
    super.tap do |status|
      HomeStatusPage.preload_render_quote_status(status) if status && instance_options[:home_quote_payloads]
    end
  end
end

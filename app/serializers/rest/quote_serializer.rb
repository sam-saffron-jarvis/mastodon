# frozen_string_literal: true

class REST::QuoteSerializer < REST::BaseQuoteSerializer
  has_one :quoted_status, serializer: REST::ShallowStatusSerializer

  def quoted_status
    super.tap do |status|
      HomeStatusPage.preload_render_quote_status(status, render_media: instance_options.fetch(:home_render_media, false)) if status && instance_options[:home_status_page]
    end
  end
end

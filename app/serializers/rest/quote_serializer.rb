# frozen_string_literal: true

class REST::QuoteSerializer < REST::BaseQuoteSerializer
  has_one :quoted_status, serializer: REST::ShallowStatusSerializer

  def quoted_status
    super.tap do |status|
      if status && instance_options[:home_status_page]
        instance_options.fetch(:relationships).preload_quote_bodies!(current_user&.account, render_media: instance_options.fetch(:home_render_media, false))
      end
    end
  end
end

# frozen_string_literal: true

class REST::BaseQuoteSerializer < ActiveModel::Serializer
  attributes :state

  def state
    quote_render.state
  end

  def quoted_status
    quote_render.quoted_status(source_requested: instance_options[:source_requested])
  end

  private

  def quote_render
    @quote_render ||= Quotes::Render.new(object, current_user&.account, relationships: instance_options[:relationships])
  end
end

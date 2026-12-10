# frozen_string_literal: true

class REST::BaseQuoteSerializer < ActiveModel::Serializer
  attributes :state

  def state
    return object.state unless object.accepted?

    # Extra states when a status is unavailable
    return 'deleted' if object.quoted_status.nil?

    status_filter.filter_state_for_quote || object.state
  end

  def quoted_status
    object.quoted_status if (object.accepted? || instance_options[:source_requested]) && object.quoted_status.present? && !object.quoted_status&.reblog? && status_filter.filter_state_for_quote != 'unauthorized'
  end

  private

  def status_filter
    @status_filter ||= begin
      instance_options[:relationships]&.preload_quote_author_relations!(current_user.account) if current_user
      target = object.quoted_status
      viewer = current_user&.account
      quote_render = instance_options[:quote_render]&.filter(object, viewer)
      quote_render ? StatusFilter.new(target, viewer, quote_render:) : StatusFilter.new(target, viewer)
    end
  end
end

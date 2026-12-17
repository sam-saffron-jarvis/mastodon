# frozen_string_literal: true

class LinkFeed < PublicFeed
  # @param [PreviewCard] preview_card
  # @param [Account] account
  # @param [Hash] options
  def initialize(preview_card, account, options = {})
    @preview_card = preview_card
    super(account, options)
  end

  # @param [Integer] limit
  # @param [Integer] max_id
  # @param [Integer] since_id
  # @param [Integer] min_id
  # @return [Array<Status>]
  def get(limit, max_id = nil, since_id = nil, min_id = nil)
    return [] if incompatible_feed_settings?

    # Unlike the live feed, a public reply can itself link the trending card.
    parts = %i(discoverable preview_card)
    binds = { limit: limit.to_i, preview_card_id: @preview_card.id }
    apply_public_filters!(parts, binds)

    load_feed_rows(PublicFeeds::Queries::PublicStatuses, parts, binds, max_id, since_id, min_id)
  end

  private

  def local_feed_setting
    Setting.local_topic_feed_access
  end

  def remote_feed_setting
    Setting.remote_topic_feed_access
  end
end

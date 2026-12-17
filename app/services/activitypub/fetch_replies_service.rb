# frozen_string_literal: true

class ActivityPub::FetchRepliesService < BaseService
  include JsonLdHelper

  # Limit of fetched replies
  MAX_REPLIES = 5

  def call(reference_uri, collection_or_uri, max_pages: 1, max_items: nil, excluded_uris: [], allow_synchronous_requests: true, batch_id: nil, request_id: nil)
    @reference_uri = reference_uri
    @reply_limit = [max_items || self.class::MAX_REPLIES, self.class::MAX_REPLIES].min
    @excluded_uris = excluded_uris.to_set
    return if @reply_limit <= 0

    unless allow_synchronous_requests
      return unless collection_or_uri.is_a?(Hash)
      return if collection_or_uri['first'].present? && !collection_or_uri['first'].is_a?(Hash)

      max_pages = 1
    end

    @items, n_pages = collection_items(collection_or_uri, max_pages: max_pages, max_items: @reply_limit, reference_uri: @reference_uri)
    return if @items.nil?

    @items = filter_replies(@items)

    WorkerBatch.new(batch_id).within do |batch|
      FetchReplyWorker.push_bulk(@items) do |reply_uri|
        [reply_uri, { 'request_id' => request_id, 'batch_id' => batch.id }]
      end
    end

    [@items, n_pages]
  end

  private

  def filter_replies(items)
    # Only fetch replies to the same server as the original status to avoid
    # amplification attacks.

    candidate_uris(items).reject { |uri| non_matching_uri_hosts?(@reference_uri, uri) }.take(reply_limit)
  end

  def candidate_uris(items)
    items.filter_map do |item|
      uri = value_or_id(item) if item.is_a?(String) || item.is_a?(Hash)
      uri if uri.is_a?(String) && !@excluded_uris&.include?(uri) && Request.valid_url?(uri)
    end.uniq
  end

  def reply_limit
    @reply_limit || self.class::MAX_REPLIES
  end
end

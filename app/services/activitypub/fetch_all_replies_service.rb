# frozen_string_literal: true

class ActivityPub::FetchAllRepliesService < ActivityPub::FetchRepliesService
  include JsonLdHelper

  # Max number of replies to fetch - for a single post
  MAX_REPLIES = 500

  def call(status_uri, collection_or_uri, max_pages: 1, batch_id: nil, request_id: nil)
    @status_uri = status_uri

    super
  end

  private

  def stored_parent_id
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      parent = if @status_uri.nil?
                 ActivityPubFetchRepliesQueries::StoredParentWithoutUri.call(db)
               elsif @status_uri.is_a?(String)
                 ActivityPubFetchRepliesQueries::StoredParent.call(db, uri: @status_uri)
               else
                 ActivityPubReplyFilterQueries::StoredParentForUris.call(db, uris: Array(@status_uri).compact)
               end
      parent&.id
    end
  end

  def filter_replies(items)
    # Find all statuses that we *shouldn't* update the replies for, and use that as a filter.
    # We don't assume that we have the statuses before they're created,
    # hence the negative filter -
    # "keep all these uris except the ones we already have"
    # instead of
    # "keep all these uris that match some conditions on existing Status objects"
    #
    # Typically we assume the number of replies we *shouldn't* fetch is smaller than the
    # replies we *should* fetch, so we also minimize the number of uris we should load here.
    uris = items.map { |item| value_or_id(item) }

    # Expand collection to get replies in the DB that were
    # - not included in the collection,
    # - that we have locally
    # - but we have no local followers and thus don't get updates/deletes for
    parent_id = stored_parent_id
    unless parent_id.nil?
      unsubscribed_replies = Status.read do |db|
        ActivityPubReplyFilterQueries::UnsubscribedReplyUris.call(db, parent_id: parent_id, uris: uris)
      end
      uris.concat(unsubscribed_replies)
    end

    unless uris.empty?
      created_cutoff = Status::FETCH_REPLIES_INITIAL_WAIT_MINUTES.ago
      fetched_cutoff = Status::FETCH_REPLIES_COOLDOWN_MINUTES.ago
      dont_update = Status.read do |db|
        ActivityPubReplyFilterQueries::DoNotUpdateUris.call(db, uris: uris, created_cutoff: created_cutoff, fetched_cutoff: fetched_cutoff)
      end

      # touch all statuses that already exist and that we're about to update
      Status.write do |db|
        ActivityPubReplyFilterQueries::TouchFetchedReplies.call(db, uris: uris, now: Time.now.utc, created_cutoff: created_cutoff, fetched_cutoff: fetched_cutoff)
      end

      # Reject all statuses that we already have in the db
      uris = (uris - dont_update).take(MAX_REPLIES)
    end

    Rails.logger.debug { "FetchAllRepliesService - #{@collection_or_uri}: Fetching filtered statuses: #{uris}" }
    uris
  end
end

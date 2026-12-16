# frozen_string_literal: true

class ActivityPub::FetchAllRepliesService < ActivityPub::FetchRepliesService
  include JsonLdHelper

  # Max number of replies to fetch - for a single post
  MAX_REPLIES = 500

  def call(status_uri, collection_or_uri, **options)
    @status_uri = status_uri

    super(status_uri, collection_or_uri, **options)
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
    uris = candidate_uris(items)

    # Expand collection to get replies in the DB that were
    # - not included in the collection,
    # - that we have locally
    # - but we have no local followers and thus don't get updates/deletes for
    parent_id = stored_parent_id
    unless parent_id.nil?
      unsubscribed_replies = Status.read do |db|
        ActivityPubReplyFilterQueries::UnsubscribedReplyUris.call(db, parent_id: parent_id, uris: uris | Array(@excluded_uris), limit: reply_limit)
      end
      uris.concat(unsubscribed_replies)
    end

    unless uris.empty?
      now = Time.current
      cutoffs = FederationReplies::FetchPolicy.cutoffs(now)
      dont_update = Status.read do |db|
        ActivityPubReplyFilterQueries::DoNotUpdateUris.call(db, uris: uris, **cutoffs)
      end
      uris = (uris - dont_update).take(reply_limit)

      # Only advance the cooldown for replies that will actually be queued.
      unless uris.empty?
        Status.write do |db|
          ActivityPubReplyFilterQueries::TouchFetchedReplies.call(db, uris: uris, now: now, **cutoffs)
        end
      end
    end

    Rails.logger.debug { "FetchAllRepliesService - #{@status_uri}: Queueing #{uris.size} replies" }
    uris
  end
end

# frozen_string_literal: true

# Opt-in experiment for ordinary local statuses. This is not a replacement for
# the Favourite lifecycle: remote federation and callback-heavy configurations stay stock.
class NativeFavourite
  Queries = NativeFavouriteQueries
  MAX_BIGINT = (2**63) - 1

  def self.enabled?
    ENV['QSQL_FAVOURITE_EXPERIMENT'] == '1' && !DatabaseHelper.replica_enabled? &&
      !Chewy.enabled? && !Mastodon::Feature.fasp_enabled?
  end

  def self.worker_enabled?
    ENV['QSQL_FAVOURITE_WORKER_EXPERIMENT'] == '1' && enabled?
  end

  def self.valid_id?(id)
    id.is_a?(Integer) && id.positive? && id <= MAX_BIGINT
  end

  def initialize(account_id, status_id)
    @account_id = account_id
    @status_id = status_id
  end

  def create(status)
    result = write do |db|
      next unless Queries::LockStatus.call(db, **target)

      yield # Keep stock favourite authorization, including viewer-side blocks.
      payload = render_payload(db)
      next unless payload

      existing_id = Queries::LockFavourite.call(db, **target)
      count = Queries::LockCount.call(db, status_id: @status_id)
      next if count.nil? || (existing_id.nil? && count == MAX_BIGINT)

      # POST /favourite uses the status's kept reblogs association; the
      # unfavourite presenter (and the shared renderer) use the unscoped map.
      payload[:reblogged] = Queries::KeptReblog.call(db, **target)

      now = Time.current
      created_id = Queries::InsertFavourite.call(db, **target, now: now) unless existing_id
      predicted_count = [count, 0].max + (created_id ? 1 : 0)
      update_count(db, predicted_count, now) if created_id
      [payload.merge(favourited: true, favourites_count: predicted_count), created_id]
    end
    return unless result

    payload, created_id = result
    if created_id
      # The stock notification worker owns preferences, grouping, filtering,
      # streaming and push. Only the creator emits these post-commit effects.
      Trends.statuses.register(status)
      LocalNotificationWorker.perform_async(status.account_id, created_id, 'Favourite', 'favourite')
      ActivityTracker.increment('activity:interactions')
    end
    encode(payload, status)
  end

  def unfavourite_response
    result = Qsql.with do |db|
      row = Queries::UnfavouriteResponse.call(db, **target)
      next unless row

      payload = render_payload(db)
      next unless payload

      count = [row.favourites_count.to_i - (row.favourite_id ? 1 : 0), 0].max
      [payload.merge(favourited: false, favourites_count: count), !row.favourite_id.nil?]
    end
    return unless result

    payload, enqueue = result
    status = ::Status.find(@status_id)
    yield(status, enqueue)
    encode(payload, status)
  end

  def delete
    write do |db|
      author_id = Queries::LockStatus.call(db, **target)
      # Self-unfavourites can invalidate the account's cleanup policy cursor.
      next false if author_id.nil? || author_id == @account_id

      favourite_id = Queries::LockFavourite.call(db, **target)
      next true unless favourite_id # The stock worker also swallows a missing favourite.

      count = Queries::LockCount.call(db, status_id: @status_id)
      next false if count.nil?

      # Preserve the stock dependent destroy. Refuse ambiguous has_one data.
      notifications = Notification.where(activity_type: 'Favourite', activity_id: favourite_id).limit(2).to_a
      next false if notifications.size > 1

      notifications.first&.destroy!
      raise 'Locked favourite disappeared' unless Queries::DeleteFavourite.call(db, id: favourite_id) == 1

      decremented_count = [count - 1, 0].max
      update_count(db, decremented_count, Time.current) if decremented_count != count
      true
    end
  end

  private

  def write
    connection = ApplicationRecord.lease_connection
    # Don't run post-commit effects at a savepoint or in a read-only role.
    return if connection.transaction_open? || connection.preventing_writes?

    ApplicationRecord.transaction { Qsql.with { |db| yield db } }
  end

  def update_count(db, count, now)
    raise 'Locked status count disappeared' unless Queries::UpdateCount.call(db, status_id: @status_id, count: count, now: now) == 1
  end

  def target
    { account_id: @account_id, status_id: @status_id }
  end

  def render_payload(db)
    row = NativeTimelineQueries::Related.call(db, ids: [@status_id]).first
    return unless row&.local && [0, 1].include?(row.visibility)
    return if row.reblog_of_id || row.quote_state || row.poll_id || row.featured_collection

    page = NativeTimeline::StatusPage.new(@account_id)
    return unless page.load(db, [row])

    payload = page.render(page.statuses.first)
    # Stock uses different preload/order rules on this endpoint. Keep uncommon
    # shapes and nested account cache effects on the original path.
    return if payload[:card] || payload[:tags].size > 1 || payload[:account].key?(:moved)

    payload
  end

  def encode(payload, status)
    # Stock reads/writes the filter cache, then the settings cache during
    # serialization, *after* the write-side effects or unfavourite enqueue.
    cached_filters = CustomFilter.cached_filters_for(@account_id)
    payload[:filtered] = CustomFilter.apply_cached_filters(cached_filters, status).map do |result|
      filter = result.filter
      {
        filter: { id: filter.id.to_s, title: filter.title, context: filter.context, expires_at: filter.expires_at, filter_action: filter.filter_action },
        keyword_matches: result.keyword_matches,
        status_matches: result.status_matches&.map(&:to_s),
      }
    end
    account = status.account
    attributes = payload.fetch(:account)
    attributes[:noindex] = account.user_prefers_noindex? if account.local?
    if Rails.application.config.x.email_subscriptions && Setting.email_subscriptions
      value = account.user_can?(:manage_email_subscriptions) && account.user_email_subscriptions_enabled?
      payload[:account] = attributes.except(:email_subscriptions).each_with_object({}) do |(key, attribute), ordered|
        ordered[key] = attribute
        ordered[:email_subscriptions] = value if key == :feature_approval
      end
    else
      attributes.delete(:email_subscriptions)
    end
    ActiveSupport::JSON.encode(payload, escape: false)
  end
end

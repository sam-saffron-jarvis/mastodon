# frozen_string_literal: true

# Opt-in ActiveRecord benchmark arm. Feed selection, relationship maps, and
# serialization are still handled by the stock home timeline.
class ArFixedHomeTimeline
  module BatchedFollows
    attr_writer :ar_fixed_following

    private

    def preloaded_relation(type, key)
      # The quote serializer's stock visibility cache keeps precedence, even
      # for accounts outside the set covered by that cache.
      return super if type != :following || @preloaded_relations&.dig(:following)

      @ar_fixed_following.fetch(key) { super }
    end
  end

  private_constant :BatchedFollows

  def initialize(statuses, viewer)
    @statuses = statuses
    @viewer = viewer
  end

  # Run before the stock presenter, in the same role in which it loads the
  # immediate quote targets and checks keyword filters.
  def preload_quotes
    quotes = @statuses.filter_map { |status| status.proper&.quote }
    preload(quotes, :quoted_status)
    preload(quotes.filter_map(&:quoted_status), %i(media_attachments preloadable_poll))
  end

  # Run in the rendering role; notably, do not read quote visibility data or
  # the batched follows from the feed replica.
  def preload_serialization
    statuses = @statuses + @statuses.filter_map(&:reblog)
    quotes = statuses.filter_map(&:quote)
    preload(quotes, %i(quoted_account quoted_status))

    quoted_statuses = quotes.filter_map(&:quoted_status)
    preload(quoted_statuses, quoted_status_associations) unless quoted_statuses.empty?

    preload_follows(statuses + quoted_statuses) if @viewer
  end

  private

  def quoted_status_associations
    # Quoted statuses normally load tags and tagged collections one at a time.
    # Neither has an ORDER BY, so batching could change their JSON array order.
    associations = Status::CACHEABLE_ASSOCIATIONS.excluding(:tags).map do |association|
      association.is_a?(Hash) ? association.except(:tagged_objects) : association
    end

    [*associations, { quote: { quoted_status: :account } }]
  end

  def preload(records, associations)
    return if records.empty?

    ActiveRecord::Associations::Preloader.new(records: records, associations: associations).call
  end

  def preload_follows(statuses)
    accounts = serialized_accounts(statuses)
    return if accounts.empty?

    viewer_id = @viewer.id
    account_ids = accounts.map(&:id).uniq
    following = account_ids.index_with(false)
    followers = account_ids.index_with(false)

    Follow.where(account_id: viewer_id, target_account_id: account_ids)
          .or(Follow.where(account_id: account_ids, target_account_id: viewer_id))
          .pluck(:account_id, :target_account_id).each do |source_id, target_id|
      following[target_id] = true if source_id == viewer_id
      followers[source_id] = true if target_id == viewer_id
    end

    set_following(@viewer, following)
    accounts.each do |account|
      set_following(account, account.id == viewer_id ? following : { viewer_id => followers.fetch(account.id) })
    end
  end

  def serialized_accounts(statuses)
    accounts = statuses.flat_map { |status| [status.account, status.preview_cards_status&.preview_card&.author_account] }.compact
    preload(accounts, moved_to_account: [:account_stat, { user: :role }])
    # Equal rows can be represented by distinct AR instances; patch each one.
    (accounts + accounts.filter_map(&:moved_to_account)).uniq(&:object_id)
  end

  def set_following(account, checks)
    account.extend(BatchedFollows)
    account.ar_fixed_following = checks
  end
end

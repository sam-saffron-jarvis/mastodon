# frozen_string_literal: true

class AccountStatusesFilter
  KEYS = %i(
    pinned
    tagged
    only_media
    exclude_replies
    exclude_reblogs
  ).freeze

  attr_reader :params, :account, :current_account

  def initialize(account, current_account, params = {})
    @account         = account
    @current_account = current_account
    @params          = params
  end

  def page(limit, max_id: nil, min_id: nil, since_id: nil)
    max = max_id.to_i if max_id.present?
    after = (min_id.presence || since_id.presence)&.to_i
    id_range = StatusGraph::Record::ID_RANGE
    return [] if limit.zero? || (max && max < id_range.begin) || (after && after > id_range.end)

    parts, binds = status_filters(include_discarded: false)
    return [] unless parts

    ascending = min_id.present?
    parts += [ascending ? :ascending : :descending, :limit]
    parts << :pin_order if !ascending && pinned? && !(tagged? || only_media? || exclude_replies? || exclude_reblogs?)
    binds[:limit] = limit
    if max && id_range.cover?(max)
      parts << :before
      binds[:before_id] = max
    end
    if after && id_range.cover?(after)
      parts << :after
      binds[:after_id] = after
    end

    statuses = read_statuses(parts, binds)
    ascending ? statuses.reverse! : statuses
  end

  def results
    Status::Collection.new(with_discarded: -> { load_statuses(include_discarded: true) }) do
      load_statuses(include_discarded: false)
    end
  end

  # Use the same visibility and blocking rules as the account timeline, but
  # read only the submitted evidence IDs and make discarded posts eligible.
  def reportable_status_ids(ids, require_all: false)
    return [] if ids.empty?

    cast_ids = ids.map { |id| Status.cast_id(id) }
    parts, binds = status_filters(include_discarded: true)
    found = if parts && cast_ids.any?
              Status.read do |db|
                AccountProfiles::Queries::ReportableAccountStatusIds.variant(*parts).call(db, **binds, ids: cast_ids.compact.uniq)
              end
            else
              []
            end
    return found unless require_all

    permitted = found.to_set
    cast_ids.zip(ids).map do |id, submitted|
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{submitted.inspect}" unless permitted.include?(id)

      id
    end
  end

  private

  def load_statuses(include_discarded:)
    parts, binds = status_filters(include_discarded:)
    return [] unless parts

    read_statuses(parts + [:descending], binds)
  end

  def read_statuses(parts, binds)
    query = AccountProfiles::Queries::AccountStatuses.variant(*parts)
    Status.read { |db| query.call(db, **binds) }.map { |row| Status.instantiate(row.to_h).preload_account(account) }
  end

  def status_filters(include_discarded:)
    return if account.unavailable?
    return if !anonymous? && !author? && blocked?

    parts = []
    binds = { account_id: account.id }
    parts << :kept unless include_discarded

    if anonymous?
      parts << :visibilities
      binds[:visibilities] = [0, 1]
    elsif author?
      if exclude_direct?
        parts << :visibilities
        binds[:visibilities] = [0, 1, 2]
      end
    else
      if exclude_direct? && follower?
        parts << :visibilities
        binds[:visibilities] = [0, 1, 2]
      elsif exclude_direct?
        parts << :visibility_public_or_private_mentioned
        binds[:viewer_id] = current_account.id
      elsif follower?
        parts << :visibility_list_or_mentioned
        binds[:viewer_id] = current_account.id
      else
        parts << :visibility_distributable_or_mentioned
        binds[:viewer_id] = current_account.id
      end

      if reblogs_may_occur?
        parts << :reblog_filter
        binds[:excluded_domains] = current_account.excluded_from_timeline_domains
        binds[:excluded_account_ids] = current_account.excluded_from_timeline_account_ids
      end
    end

    parts << :pinned if pinned?
    parts << :media if only_media?
    parts << :no_replies if exclude_replies?
    parts << :no_reblogs if exclude_reblogs?

    if tagged?
      tag = Tag.find_normalized(params[:tagged])
      return unless tag

      parts << :tagged
      binds[:tag_id] = tag.id
    end

    [parts, binds]
  end

  def anonymous?
    current_account.nil?
  end

  def author?
    current_account.id == account.id
  end

  def blocked?
    account.blocking?(current_account) || (current_account.domain.present? && account.domain_blocking?(current_account.domain))
  end

  def follower?
    current_account.following?(account)
  end

  def reblogs_may_occur?
    !exclude_reblogs? && !only_media? && !tagged?
  end

  def pinned?
    truthy_param?(:pinned)
  end

  def only_media?
    truthy_param?(:only_media)
  end

  def exclude_direct?
    truthy_param?(:exclude_direct)
  end

  def exclude_replies?
    truthy_param?(:exclude_replies)
  end

  def exclude_reblogs?
    truthy_param?(:exclude_reblogs)
  end

  def tagged?
    params[:tagged].present?
  end

  def truthy_param?(key)
    ActiveModel::Type::Boolean.new.cast(params[key])
  end
end

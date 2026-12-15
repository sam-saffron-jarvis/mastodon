# frozen_string_literal: true

class Api::V1::MutesController < Api::BaseController
  include Api::AccountSafetyIndexAuth

  before_action -> { doorkeeper_authorize! :follow, :read, :'read:mutes' }
  before_action :require_user!
  after_action :insert_pagination_headers

  def index
    @accounts = load_accounts
    render json: @accounts, each_serializer: REST::MutedAccountSerializer, mute_expires_at: live_expires_at
  end

  private

  def load_accounts
    return [] if paginated_mutes.empty?

    ids = paginated_mutes.map(&:target_account_id)
    rows = Account.read { |db| AccountQueries::WithUserAndStatForIds.call(db, ids:) }
    accounts_by_id = rows.to_h do |row|
      account = Account.instantiate(row.account_attributes)
      account.preload_user(User.instantiate(row.user_attributes))
      account.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
      [account.id, account]
    end

    ids.filter_map { |id| accounts_by_id[id] }
  end

  # The page rows already hold the mute expiry the serializer used to re-read.
  def live_expires_at
    now = Time.now.utc

    paginated_mutes.to_h do |mute|
      expires_at = mute.expires_at
      expires_at = nil if expires_at && expires_at < now
      [mute.target_account_id, expires_at]
    end
  end

  def paginated_mutes
    @paginated_mutes ||= NativeMute.page(
      current_account.id,
      limit_param(DEFAULT_ACCOUNTS_LIMIT),
      params[:max_id],
      params[:since_id]
    )
  end

  def next_path
    api_v1_mutes_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_mutes_url pagination_params(since_id: pagination_since_id) unless paginated_mutes.empty?
  end

  def pagination_collection
    paginated_mutes
  end

  def records_continue?
    paginated_mutes.size == limit_param(DEFAULT_ACCOUNTS_LIMIT)
  end
end

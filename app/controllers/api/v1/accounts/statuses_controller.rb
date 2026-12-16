# frozen_string_literal: true

class Api::V1::Accounts::StatusesController < Api::V1::Accounts::BaseController
  before_action -> { authorize_if_got_token! :read, :'read:statuses' }
  before_action :set_account

  after_action :insert_pagination_headers

  def index
    cache_if_unauthenticated!
    render_reads = !replica_enabled?
    filter = AccountStatusesFilter.new(@account, current_account, params)
    cursors = params_slice(:max_id, :since_id, :min_id).to_h.symbolize_keys
    limit = limit_param(DEFAULT_STATUSES_LIMIT)
    @statuses = if render_reads
                  HomeStatusPage.project(filter.page_rows(limit, **cursors), render_media: true)
                else
                  HomeStatusPage.preload(filter.page(limit, **cursors))
                end
    HomeStatusPage.preload_quote_targets(@statuses)
    HomeStatusPage.preload_render_quote_accounts(@statuses)
    relationships = StatusRelationshipsPresenter.new(@statuses, current_user&.account_id, batch_flags: true)
    page = REST::Timeline.new(current_user, relationships, home_render_media: render_reads,
                              poll_read_source: (GroupedNotificationPollReads if render_reads),
                              emoji_read_source: (HomeStatusRenderReads if render_reads),
                              everyone_role_loader: -> { @account_status_everyone_role ||= NativeApiAuth.everyone_role })
    render json: ActiveSupport::JSON.encode(page.posts(@statuses), escape: false)
  end

  private

  def pagination_params(core_params)
    params.slice(:limit, *AccountStatusesFilter::KEYS).permit(:limit, *AccountStatusesFilter::KEYS).merge(core_params)
  end

  def next_path
    api_v1_account_statuses_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_account_statuses_url pagination_params(min_id: pagination_since_id) unless @statuses.empty?
  end

  def records_continue?
    @statuses.any? && @statuses.size == limit_param(DEFAULT_STATUSES_LIMIT)
  end

  def pagination_collection
    @statuses
  end
end

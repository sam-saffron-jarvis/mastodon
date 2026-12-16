# frozen_string_literal: true

class Api::V1::Timelines::BaseController < Api::BaseController
  after_action :insert_pagination_headers, unless: -> { @statuses.empty? }

  private

  def timeline_rows(allowed_params, topic: false)
    return unless native_status_read_supported?(allowed_params, allow_replica: true)
    return if topic && !params[:id].is_a?(String)

    feed = NativeTimeline::FeedPage.new(current_account, limit: limit_param(DEFAULT_STATUSES_LIMIT), params:)
    feed.public_status_rows(topic:)
  end

  # Direct pages, model fallbacks and replicas use the same wire expansion.
  # Resolve media owners during rendering only when the page is not a replica.
  def render_timeline(rows, &fallback)
    direct = rows && !replica_enabled? && request.headers['X-Qsql-Native'] != '1'
    @statuses = if direct
                  HomeStatusPage.project(rows, render_media: true)
                else
                  records = rows ? rows.map { |row| Status.instantiate(row.to_h) } : fallback.call
                  HomeStatusPage.preload(records, render_media: false)
                end
    HomeStatusPage.preload_quote_targets(@statuses)
    relationships = StatusRelationshipsPresenter.new(@statuses, current_user&.account_id, batch_flags: true)
    HomeStatusPage.preload_render_quote_accounts(@statuses, render_media: direct)
    page = REST::Timeline.new(current_user, relationships, home_render_media: direct,
                              emoji_read_source: (HomeStatusRenderReads if direct), follow_read_source: (HomeStatusRenderReads if direct),
                              everyone_role_loader: -> { @timeline_everyone_role ||= NativeApiAuth.everyone_role })
    render json: ActiveSupport::JSON.encode(page.posts(@statuses), escape: false)
  end

  def pagination_collection
    @statuses
  end

  def next_path_params
    permitted_params.merge(max_id: pagination_max_id)
  end

  def prev_path_params
    permitted_params.merge(min_id: pagination_since_id)
  end

  def permitted_params
    params
      .slice(*self.class::PERMITTED_PARAMS)
      .permit(*self.class::PERMITTED_PARAMS)
  end
end
